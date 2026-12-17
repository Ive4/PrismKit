// SPDX-License-Identifier: MIT

import AppKit
import CoreGraphics
import Foundation

struct StatusTrioIconState: Equatable {
    var style: StatusTrioIconStyle = .ring
    var size: StatusTrioIconSize = .medium
    var colorMode: StatusTrioColorMode = .semantic
    var hasBattery: Bool = true
    var batteryPercent: Int = 100
    var isCharging: Bool = false
    var externalConnected: Bool = false
    var isLowPowerMode: Bool = false
    var connectionKind: StatusTrioConnectionKind = .wifi
    var signalBars: Int = 3
    var isBluetoothAudioActive: Bool = false
    var volume: Double = 0.5
    var isOutputMuted: Bool = false
}

enum StatusTrioIconTint: Equatable {
    case darkMenuBar
    case lightMenuBar

    var isDarkMenuBar: Bool { self == .darkMenuBar }
}

/// 纯 CoreGraphics 矢量渲染 Status Trio 菜单栏图标（圆环三合一 / 紧凑胶囊），高度严格 <= 22pt 防菜单栏裁切。
enum StatusTrioIconRenderer {
    static let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    static func iconSize(
        style: StatusTrioIconStyle,
        size: StatusTrioIconSize,
        hasBattery: Bool
    ) -> NSSize {
        switch style {
        case .ring:
            switch size {
            case .small: NSSize(width: 19, height: 19)
            case .medium: NSSize(width: 21, height: 21)
            case .large: NSSize(width: 22, height: 22)
            }
        case .capsule:
            switch size {
            case .small: NSSize(width: hasBattery ? 36 : 24, height: 20)
            case .medium: NSSize(width: hasBattery ? 40 : 26, height: 21)
            case .large: NSSize(width: hasBattery ? 44 : 28, height: 22)
            }
        }
    }

    static func backingScale() -> CGFloat {
        let maxScreen = NSScreen.screens.map(\.backingScaleFactor).max() ?? 2
        return max(1, maxScreen)
    }

    static func renderNSImage(
        state: StatusTrioIconState,
        tint: StatusTrioIconTint,
        scale: CGFloat = backingScale()
    ) -> NSImage? {
        let size = iconSize(style: state.style, size: state.size, hasBattery: state.hasBattery)
        guard let cg = renderCGImage(state: state, tint: tint, scale: scale) else { return nil }
        return NSImage(cgImage: cg, size: size)
    }

    static func renderCGImage(
        state: StatusTrioIconState,
        tint: StatusTrioIconTint,
        scale: CGFloat = backingScale()
    ) -> CGImage? {
        let logicalSize = iconSize(style: state.style, size: state.size, hasBattery: state.hasBattery)
        let safeScale = max(1, scale)
        let pixelWidth = max(1, Int((logicalSize.width * safeScale).rounded()))
        let pixelHeight = max(1, Int((logicalSize.height * safeScale).rounded()))

        guard let context = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: sRGBColorSpace,
            bitmapInfo: CGBitmapInfo(
                rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            )
        ) else {
            return nil
        }

        context.clear(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        context.translateBy(x: 0, y: CGFloat(pixelHeight))
        context.scaleBy(x: safeScale, y: -safeScale)

        let palette = Palette(tint: tint, colorMode: state.colorMode)
        switch state.style {
        case .ring:
            drawRingStyle(state: state, size: logicalSize, palette: palette, in: context)
        case .capsule:
            drawCapsuleStyle(state: state, size: logicalSize, palette: palette, in: context)
        }
        return context.makeImage()
    }

    // MARK: - Palette

    private struct Palette {
        let base: CGColor
        let muted: CGColor
        let green: CGColor
        let yellow: CGColor
        let red: CGColor
        let blue: CGColor

        init(tint: StatusTrioIconTint, colorMode: StatusTrioColorMode) {
            let isDark = tint.isDarkMenuBar
            base = isDark
                ? Self.rgba(1, 1, 1, 0.96)
                : Self.rgba(0, 0, 0, 0.90)
            muted = isDark
                ? Self.rgba(1, 1, 1, 0.28)
                : Self.rgba(0, 0, 0, 0.24)

            if colorMode == .semantic {
                green = isDark ? Self.rgba(0.24, 0.87, 0.45, 1) : Self.rgba(0.11, 0.68, 0.30, 1)
                yellow = isDark ? Self.rgba(1.00, 0.82, 0.20, 1) : Self.rgba(0.84, 0.56, 0.04, 1)
                red = isDark ? Self.rgba(1.00, 0.36, 0.34, 1) : Self.rgba(0.86, 0.16, 0.16, 1)
                blue = isDark ? Self.rgba(0.32, 0.68, 1.00, 1) : Self.rgba(0.06, 0.46, 0.92, 1)
            } else {
                green = base
                yellow = base
                red = base
                blue = base
            }
        }

        private static func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat) -> CGColor {
            CGColor(colorSpace: StatusTrioIconRenderer.sRGBColorSpace, components: [r, g, b, a])
                ?? CGColor(red: r, green: g, blue: b, alpha: a)
        }
    }

    // MARK: - Ring Style

    private static func drawRingStyle(
        state: StatusTrioIconState,
        size: NSSize,
        palette: Palette,
        in context: CGContext
    ) {
        let s = min(size.width, size.height) / 21.0
        let center = CGPoint(x: size.width * 0.5, y: size.height * 0.50)
        let radius = 8.4 * s
        let ringWidth = max(1.4, 1.85 * s)

        // 底部开口马蹄弧：140° -> 400°（经顶部 270°），在 flipped Y-down 下正下方留出 100° 开口放音量条。
        let startAngle = CGFloat(140.0 * .pi / 180.0)
        let fullSpan = CGFloat(260.0 * .pi / 180.0)
        let endAngle = startAngle + fullSpan

        // 1. 外圈电池底轨
        context.saveGState()
        context.setLineCap(.round)
        context.setLineWidth(ringWidth)
        context.setStrokeColor(palette.muted)
        context.beginPath()
        context.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: false)
        context.strokePath()

        // 2. 外圈电池进度弧
        if state.hasBattery {
            let clampedPct = min(100, max(0, state.batteryPercent))
            let fraction = CGFloat(clampedPct) / 100.0
            let progressColor: CGColor
            if state.isCharging {
                progressColor = palette.green
            } else if state.isLowPowerMode {
                progressColor = palette.yellow
            } else if clampedPct <= 20 {
                progressColor = palette.red
            } else {
                progressColor = palette.base
            }

            if fraction > 0.01 {
                context.setStrokeColor(progressColor)
                context.beginPath()
                context.addArc(
                    center: center,
                    radius: radius,
                    startAngle: startAngle,
                    endAngle: startAngle + fullSpan * fraction,
                    clockwise: false
                )
                context.strokePath()
            }

            if state.isCharging {
                drawTinyBolt(
                    at: CGPoint(x: center.x, y: center.y - radius + 0.1 * s),
                    scale: s * 0.95,
                    color: palette.green,
                    in: context
                )
            }
        }
        context.restoreGState()

        // 3. 中心槽位：蓝牙耳机 / 以太网 / Wi-Fi 信号
        let centerOrigin = CGPoint(x: center.x, y: center.y - 0.35 * s)
        if state.isBluetoothAudioActive {
            drawBluetoothHeadphones(
                center: centerOrigin,
                scale: s * 0.95,
                color: palette.blue,
                in: context
            )
        } else {
            drawConnectivitySymbol(
                kind: state.connectionKind,
                signalBars: state.signalBars,
                center: centerOrigin,
                scale: s * 0.95,
                palette: palette,
                in: context
            )
        }

        // 4. 底部开口音量条 / 静音
        drawBottomVolumeMeters(
            volume: state.volume,
            isMuted: state.isOutputMuted,
            isBluetoothAudio: state.isBluetoothAudioActive,
            center: CGPoint(x: center.x, y: size.height - 2.7 * s),
            scale: s,
            palette: palette,
            in: context
        )
    }

    private static func drawBottomVolumeMeters(
        volume: Double,
        isMuted: Bool,
        isBluetoothAudio: Bool,
        center: CGPoint,
        scale s: CGFloat,
        palette: Palette,
        in context: CGContext
    ) {
        let clamped = StatusTrioAudioController.clampedVolume(volume)
        let activeColor: CGColor = (isMuted || clamped <= 0.001)
            ? palette.red
            : (isBluetoothAudio ? palette.blue : palette.base)

        if isMuted || clamped <= 0.001 {
            // 底部柔和底条 + 清晰小叉号表示静音
            let barCount = 5
            let barW = 1.35 * s
            let gap = 0.85 * s
            let totalW = CGFloat(barCount) * barW + CGFloat(barCount - 1) * gap
            let startX = center.x - totalW * 0.5
            context.setFillColor(palette.muted)
            for i in 0..<barCount {
                let h = (1.6 + CGFloat(i) * 0.35) * s
                let rect = CGRect(x: startX + CGFloat(i) * (barW + gap), y: center.y - h * 0.5, width: barW, height: h)
                fillRoundedRect(rect, radius: barW * 0.5, in: context)
            }

            let crossHalf = 1.9 * s
            context.saveGState()
            context.setStrokeColor(activeColor)
            context.setLineWidth(max(1.15, 1.35 * s))
            context.setLineCap(.round)
            context.beginPath()
            context.move(to: CGPoint(x: center.x - crossHalf, y: center.y - crossHalf))
            context.addLine(to: CGPoint(x: center.x + crossHalf, y: center.y + crossHalf))
            context.move(to: CGPoint(x: center.x + crossHalf, y: center.y - crossHalf))
            context.addLine(to: CGPoint(x: center.x - crossHalf, y: center.y + crossHalf))
            context.strokePath()
            context.restoreGState()
            return
        }

        let barCount = 5
        let litBars = max(1, Int((clamped * Double(barCount)).rounded(.up)))
        let barW = 1.35 * s
        let gap = 0.85 * s
        let totalW = CGFloat(barCount) * barW + CGFloat(barCount - 1) * gap
        let startX = center.x - totalW * 0.5

        for i in 0..<barCount {
            let h = (1.7 + CGFloat(i) * 0.45) * s
            let rect = CGRect(
                x: startX + CGFloat(i) * (barW + gap),
                y: center.y + 1.2 * s - h,
                width: barW,
                height: h
            )
            context.setFillColor(i < litBars ? activeColor : palette.muted)
            fillRoundedRect(rect, radius: barW * 0.5, in: context)
        }
    }

    // MARK: - Capsule Style

    private static func drawCapsuleStyle(
        state: StatusTrioIconState,
        size: NSSize,
        palette: Palette,
        in context: CGContext
    ) {
        let s = size.height / 21.0
        let midY = size.height * 0.5

        // 外框微胶囊轮廓
        let outerRect = CGRect(x: 0.75 * s, y: 1.5 * s, width: size.width - 1.5 * s, height: size.height - 3.0 * s)
        context.saveGState()
        context.setStrokeColor(palette.muted)
        context.setLineWidth(max(0.9, 1.0 * s))
        let outerPath = CGPath(roundedRect: outerRect, cornerWidth: outerRect.height * 0.5, cornerHeight: outerRect.height * 0.5, transform: nil)
        context.addPath(outerPath)
        context.strokePath()
        context.restoreGState()

        let slotCentersX: [CGFloat]
        if state.hasBattery {
            slotCentersX = [size.width * 0.22, size.width * 0.50, size.width * 0.78]
        } else {
            slotCentersX = [size.width * 0.30, size.width * 0.70]
        }

        // 槽 1：网络或蓝牙音频
        let slot1 = CGPoint(x: slotCentersX[0], y: midY)
        if state.isBluetoothAudioActive {
            drawBluetoothHeadphones(center: slot1, scale: s * 0.88, color: palette.blue, in: context)
        } else {
            drawConnectivitySymbol(
                kind: state.connectionKind,
                signalBars: state.signalBars,
                center: slot1,
                scale: s * 0.88,
                palette: palette,
                in: context
            )
        }

        // 槽 2：扬声器音量
        drawCompactSpeaker(
            volume: state.volume,
            isMuted: state.isOutputMuted,
            isBluetoothAudio: state.isBluetoothAudioActive,
            center: CGPoint(x: slotCentersX[1], y: midY),
            scale: s * 0.90,
            palette: palette,
            in: context
        )

        // 槽 3：迷你横向电池
        if state.hasBattery, slotCentersX.count > 2 {
            drawMiniBattery(
                percent: state.batteryPercent,
                isCharging: state.isCharging,
                isLowPowerMode: state.isLowPowerMode,
                center: CGPoint(x: slotCentersX[2], y: midY),
                scale: s * 0.92,
                palette: palette,
                in: context
            )
        }
    }

    // MARK: - Shared Vector Glyphs

    private static func drawConnectivitySymbol(
        kind: StatusTrioConnectionKind,
        signalBars: Int,
        center: CGPoint,
        scale s: CGFloat,
        palette: Palette,
        in context: CGContext
    ) {
        switch kind {
        case .ethernet:
            // 以太网方口轮廓 + 顶部三脚
            context.saveGState()
            let box = CGRect(x: center.x - 4.0 * s, y: center.y - 3.3 * s, width: 8.0 * s, height: 6.4 * s)
            context.setStrokeColor(palette.base)
            context.setLineWidth(max(1.0, 1.1 * s))
            context.addPath(CGPath(roundedRect: box, cornerWidth: 1.2 * s, cornerHeight: 1.2 * s, transform: nil))
            context.strokePath()
            context.setFillColor(palette.base)
            for dx in [-1.8, 0.0, 1.8] {
                context.fill(CGRect(x: center.x + CGFloat(dx) * s - 0.45 * s, y: box.minY + 0.6 * s, width: 0.9 * s, height: 2.0 * s))
            }
            context.restoreGState()

        case .wifi, .disconnected, .wifiOff:
            let dotCenter = CGPoint(x: center.x, y: center.y + 2.9 * s)
            let litBars = kind == .wifi ? max(1, min(3, signalBars)) : 0
            let startAngle = CGFloat(-135.0 * .pi / 180.0)
            let endAngle = CGFloat(-45.0 * .pi / 180.0)

            context.saveGState()
            context.setLineCap(.round)
            context.setLineWidth(max(1.0, 1.15 * s))

            for ringIndex in 1...3 {
                let r = CGFloat(ringIndex) * 2.1 * s
                let active = ringIndex <= litBars
                context.setStrokeColor(active ? palette.base : palette.muted)
                context.beginPath()
                context.addArc(center: dotCenter, radius: r, startAngle: startAngle, endAngle: endAngle, clockwise: false)
                context.strokePath()
            }

            let dotR = 0.85 * s
            context.setFillColor(kind == .wifi ? palette.base : palette.muted)
            context.fillEllipse(in: CGRect(x: dotCenter.x - dotR, y: dotCenter.y - dotR, width: dotR * 2, height: dotR * 2))

            if kind == .wifiOff {
                context.setStrokeColor(palette.red)
                context.setLineWidth(max(1.05, 1.2 * s))
                context.beginPath()
                context.move(to: CGPoint(x: center.x - 4.0 * s, y: center.y + 3.2 * s))
                context.addLine(to: CGPoint(x: center.x + 4.0 * s, y: center.y - 3.6 * s))
                context.strokePath()
            }
            context.restoreGState()
        }
    }

    private static func drawBluetoothHeadphones(
        center: CGPoint,
        scale s: CGFloat,
        color: CGColor,
        in context: CGContext
    ) {
        context.saveGState()
        context.setStrokeColor(color)
        context.setFillColor(color)
        context.setLineCap(.round)
        context.setLineWidth(max(1.05, 1.2 * s))

        // 头梁弧
        let bandCenter = CGPoint(x: center.x, y: center.y + 0.5 * s)
        context.beginPath()
        context.addArc(
            center: bandCenter,
            radius: 3.7 * s,
            startAngle: CGFloat.pi,
            endAngle: CGFloat.pi * 2,
            clockwise: false
        )
        context.strokePath()

        // 左右耳罩
        let leftCup = CGRect(x: center.x - 4.4 * s, y: center.y + 0.3 * s, width: 1.9 * s, height: 3.6 * s)
        let rightCup = CGRect(x: center.x + 2.5 * s, y: center.y + 0.3 * s, width: 1.9 * s, height: 3.6 * s)
        fillRoundedRect(leftCup, radius: 0.85 * s, in: context)
        fillRoundedRect(rightCup, radius: 0.85 * s, in: context)
        context.restoreGState()
    }

    private static func drawCompactSpeaker(
        volume: Double,
        isMuted: Bool,
        isBluetoothAudio: Bool,
        center: CGPoint,
        scale s: CGFloat,
        palette: Palette,
        in context: CGContext
    ) {
        let clamped = StatusTrioAudioController.clampedVolume(volume)
        let mutedNow = isMuted || clamped <= 0.001
        let activeColor: CGColor = mutedNow ? palette.red : (isBluetoothAudio ? palette.blue : palette.base)

        context.saveGState()
        context.setFillColor(activeColor)
        context.setStrokeColor(activeColor)
        context.setLineCap(.round)
        context.setLineWidth(max(1.0, 1.1 * s))

        // 扬声器机身
        let x0 = center.x - 4.1 * s
        let path = CGMutablePath()
        path.move(to: CGPoint(x: x0, y: center.y - 1.5 * s))
        path.addLine(to: CGPoint(x: x0 + 1.8 * s, y: center.y - 1.5 * s))
        path.addLine(to: CGPoint(x: x0 + 3.8 * s, y: center.y - 3.3 * s))
        path.addLine(to: CGPoint(x: x0 + 3.8 * s, y: center.y + 3.3 * s))
        path.addLine(to: CGPoint(x: x0 + 1.8 * s, y: center.y + 1.5 * s))
        path.addLine(to: CGPoint(x: x0, y: center.y + 1.5 * s))
        path.closeSubpath()
        context.addPath(path)
        context.fillPath()

        if mutedNow {
            let cx = center.x + 2.2 * s
            context.beginPath()
            context.move(to: CGPoint(x: cx - 1.6 * s, y: center.y - 1.6 * s))
            context.addLine(to: CGPoint(x: cx + 1.6 * s, y: center.y + 1.6 * s))
            context.move(to: CGPoint(x: cx + 1.6 * s, y: center.y - 1.6 * s))
            context.addLine(to: CGPoint(x: cx - 1.6 * s, y: center.y + 1.6 * s))
            context.strokePath()
        } else {
            let waves = clamped >= 0.55 ? 2 : 1
            for wave in 1...2 {
                let r = CGFloat(wave) * 2.1 * s
                context.setStrokeColor(wave <= waves ? activeColor : palette.muted)
                context.beginPath()
                context.addArc(
                    center: CGPoint(x: x0 + 3.5 * s, y: center.y),
                    radius: r,
                    startAngle: CGFloat(-45.0 * .pi / 180.0),
                    endAngle: CGFloat(45.0 * .pi / 180.0),
                    clockwise: false
                )
                context.strokePath()
            }
        }
        context.restoreGState()
    }

    private static func drawMiniBattery(
        percent: Int,
        isCharging: Bool,
        isLowPowerMode: Bool,
        center: CGPoint,
        scale s: CGFloat,
        palette: Palette,
        in context: CGContext
    ) {
        let clampedPct = min(100, max(0, percent))
        let w = 10.0 * s
        let h = 5.8 * s
        let body = CGRect(x: center.x - w * 0.5 - 0.6 * s, y: center.y - h * 0.5, width: w, height: h)

        context.saveGState()
        context.setStrokeColor(palette.base)
        context.setLineWidth(max(0.9, 1.0 * s))
        context.addPath(CGPath(roundedRect: body, cornerWidth: 1.6 * s, cornerHeight: 1.6 * s, transform: nil))
        context.strokePath()

        // 电池正极凸起
        context.setFillColor(palette.muted)
        let cap = CGRect(x: body.maxX + 0.5 * s, y: center.y - 1.3 * s, width: 1.1 * s, height: 2.6 * s)
        fillRoundedRect(cap, radius: 0.5 * s, in: context)

        let fillColor: CGColor
        if isCharging {
            fillColor = palette.green
        } else if isLowPowerMode {
            fillColor = palette.yellow
        } else if clampedPct <= 20 {
            fillColor = palette.red
        } else {
            fillColor = palette.base
        }

        let innerMaxW = max(1, body.width - 2.6 * s)
        let fillW = innerMaxW * CGFloat(clampedPct) / 100.0
        if fillW > 0.2 {
            context.setFillColor(fillColor)
            let fillRect = CGRect(
                x: body.minX + 1.3 * s,
                y: body.minY + 1.3 * s,
                width: max(1.0 * s, fillW),
                height: body.height - 2.6 * s
            )
            fillRoundedRect(fillRect, radius: 0.7 * s, in: context)
        }

        if isCharging {
            drawTinyBolt(at: CGPoint(x: body.midX, y: body.midY), scale: s * 0.72, color: palette.green, in: context)
        }
        context.restoreGState()
    }

    private static func drawTinyBolt(
        at center: CGPoint,
        scale s: CGFloat,
        color: CGColor,
        in context: CGContext
    ) {
        context.saveGState()
        context.setFillColor(color)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: center.x + 0.7 * s, y: center.y - 2.3 * s))
        path.addLine(to: CGPoint(x: center.x - 1.5 * s, y: center.y + 0.3 * s))
        path.addLine(to: CGPoint(x: center.x - 0.1 * s, y: center.y + 0.3 * s))
        path.addLine(to: CGPoint(x: center.x - 0.7 * s, y: center.y + 2.3 * s))
        path.addLine(to: CGPoint(x: center.x + 1.5 * s, y: center.y - 0.3 * s))
        path.addLine(to: CGPoint(x: center.x + 0.1 * s, y: center.y - 0.3 * s))
        path.closeSubpath()
        context.addPath(path)
        context.fillPath()
        context.restoreGState()
    }

    private static func fillRoundedRect(_ rect: CGRect, radius: CGFloat, in context: CGContext) {
        let clampedR = min(radius, min(rect.width, rect.height) * 0.5)
        context.addPath(CGPath(roundedRect: rect, cornerWidth: clampedR, cornerHeight: clampedR, transform: nil))
        context.fillPath()
    }
}
