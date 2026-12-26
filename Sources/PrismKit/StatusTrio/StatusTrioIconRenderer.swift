// SPDX-License-Identifier: MIT

import AppKit
import CoreGraphics
import Foundation

/// Status Trio 菜单栏图标展示的充电管理语义状态（与 `ChargingPhase` 保持映射，便于纯渲染层独立测试）。
enum StatusTrioChargingVisualState: Equatable {
    case system
    case chargingToLimit(limit: Int)
    case holdingAtLimit(limit: Int, fallbackCutoff: Bool)
    case sailingCharging(lower: Int, upper: Int)
    case sailingHolding(lower: Int, upper: Int, fallbackCutoff: Bool)
    case dischargingToLimit(target: Int)
    case toppingUp
    case heatPaused
    case heatWarning

    static func from(
        config: ChargingConfig,
        phase: ChargingPhase,
        helperReady: Bool = true
    ) -> StatusTrioChargingVisualState {
        guard config.mode != .system, helperReady else {
            return .system
        }
        switch phase {
        case .chargingToLimit(let limit):
            return .chargingToLimit(limit: limit)
        case .holdingAtLimit(let limit):
            return .holdingAtLimit(limit: limit, fallbackCutoff: false)
        case .holdingAtLimitFallback(let limit):
            return .holdingAtLimit(limit: limit, fallbackCutoff: true)
        case .sailingCharging(let lower, let upper):
            return .sailingCharging(lower: lower, upper: upper)
        case .sailingHolding(let lower, let upper):
            return .sailingHolding(lower: lower, upper: upper, fallbackCutoff: false)
        case .sailingHoldingFallback(let lower, let upper):
            return .sailingHolding(lower: lower, upper: upper, fallbackCutoff: true)
        case .dischargingToLimit(let target):
            return .dischargingToLimit(target: target)
        case .toppingUp:
            return .toppingUp
        case .heatPaused:
            return .heatPaused
        case .heatWarning:
            return .heatWarning
        case .noBattery, .systemManaged, .onBattery, .topUpComplete, .unsupported:
            return .system
        }
    }
}

struct StatusTrioIconState: Equatable {
    var style: StatusTrioIconStyle = .ring
    var size: StatusTrioIconSize = .medium
    var colorMode: StatusTrioColorMode = .semantic
    var hasBattery: Bool = true
    var batteryPercent: Int = 100
    var isCharging: Bool = false
    var externalConnected: Bool = false
    var isLowPowerMode: Bool = false
    var chargingState: StatusTrioChargingVisualState = .system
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

    // MARK: - Palette & Battery Visual Plan

    private struct Palette {
        let isSemantic: Bool
        let base: CGColor
        let muted: CGColor
        let green: CGColor
        let mint: CGColor
        let teal: CGColor
        let sailingBlue: CGColor
        let sailingTrack: CGColor
        let yellow: CGColor
        let orange: CGColor
        let red: CGColor
        let blue: CGColor

        var bluetoothColor: CGColor { isSemantic ? blue : base }
        var wifiOffSlashColor: CGColor { isSemantic ? red : base }
        var disconnectedDotColor: CGColor { isSemantic ? orange : base }

        init(tint: StatusTrioIconTint, colorMode: StatusTrioColorMode) {
            let isDark = tint.isDarkMenuBar
            isSemantic = (colorMode == .semantic)
            base = isDark
                ? Self.rgba(1, 1, 1, 0.96)
                : Self.rgba(0, 0, 0, 0.90)
            muted = isDark
                ? Self.rgba(1, 1, 1, 0.28)
                : Self.rgba(0, 0, 0, 0.24)

            green = isDark ? Self.rgba(0.19, 0.88, 0.42, 1) : Self.rgba(0.08, 0.62, 0.26, 1)
            mint = isDark ? Self.rgba(0.36, 0.90, 0.63, 1) : Self.rgba(0.09, 0.59, 0.35, 1)
            teal = isDark ? Self.rgba(0.13, 0.83, 0.77, 1) : Self.rgba(0.04, 0.54, 0.50, 1)
            sailingBlue = isDark ? Self.rgba(0.22, 0.71, 1.00, 1) : Self.rgba(0.04, 0.45, 0.87, 1)
            sailingTrack = isSemantic
                ? (isDark ? Self.rgba(0.22, 0.71, 1.00, 0.38) : Self.rgba(0.04, 0.45, 0.87, 0.30))
                : (isDark ? Self.rgba(0.22, 0.71, 1.00, 0.30) : Self.rgba(0.04, 0.45, 0.87, 0.24))
            yellow = isDark ? Self.rgba(1.00, 0.83, 0.15, 1) : Self.rgba(0.77, 0.51, 0.00, 1)
            orange = isDark ? Self.rgba(1.00, 0.59, 0.16, 1) : Self.rgba(0.84, 0.37, 0.00, 1)
            red = isDark ? Self.rgba(1.00, 0.31, 0.29, 1) : Self.rgba(0.85, 0.13, 0.13, 1)
            blue = isDark ? Self.rgba(0.28, 0.66, 1.00, 1) : Self.rgba(0.04, 0.42, 0.88, 1)
        }

        private static func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat) -> CGColor {
            CGColor(colorSpace: StatusTrioIconRenderer.sRGBColorSpace, components: [r, g, b, a])
                ?? CGColor(red: r, green: g, blue: b, alpha: a)
        }
    }

    private enum BatteryBadgeKind {
        case bolt
        case plug
        case pause
        case dischargeDown
        case ecoLeaf
        case warning
    }

    private struct BatteryVisualPlan {
        let progressColor: CGColor
        let outlineTinted: Bool
        let badge: BatteryBadgeKind?
        let badgeColor: CGColor
        let limitMarkPercent: Int?
        let sailingLowerPercent: Int?
        let tickColor: CGColor
        let showTopUpCapDot: Bool
    }

    private static func resolveBatteryVisual(
        state: StatusTrioIconState,
        palette: Palette
    ) -> BatteryVisualPlan {
        let clampedPct = min(100, max(0, state.batteryPercent))
        let ecoOr: (CGColor) -> CGColor = { normal in
            state.isLowPowerMode ? palette.yellow : normal
        }
        let arcColor: (CGColor, Bool) -> CGColor = { semanticColor, keepInMonochrome in
            (palette.isSemantic || keepInMonochrome) ? semanticColor : palette.base
        }

        switch state.chargingState {
        case .heatPaused, .heatWarning:
            return BatteryVisualPlan(
                progressColor: arcColor(palette.red, true),
                outlineTinted: true,
                badge: .warning,
                badgeColor: palette.red,
                limitMarkPercent: nil,
                sailingLowerPercent: nil,
                tickColor: palette.red,
                showTopUpCapDot: false
            )

        case .dischargingToLimit(let target):
            return BatteryVisualPlan(
                progressColor: arcColor(palette.orange, false),
                outlineTinted: true,
                badge: .dischargeDown,
                badgeColor: palette.orange,
                limitMarkPercent: target,
                sailingLowerPercent: nil,
                tickColor: palette.orange,
                showTopUpCapDot: false
            )

        case .toppingUp:
            return BatteryVisualPlan(
                progressColor: arcColor(ecoOr(palette.green), state.isLowPowerMode),
                outlineTinted: true,
                badge: .bolt,
                badgeColor: palette.orange,
                limitMarkPercent: nil,
                sailingLowerPercent: nil,
                tickColor: palette.orange,
                showTopUpCapDot: true
            )

        case .holdingAtLimit(let limit, let fallbackCutoff):
            let badgeColor = ecoOr(palette.teal)
            return BatteryVisualPlan(
                progressColor: arcColor(badgeColor, state.isLowPowerMode),
                outlineTinted: true,
                badge: fallbackCutoff ? .pause : .plug,
                badgeColor: badgeColor,
                limitMarkPercent: limit,
                sailingLowerPercent: nil,
                tickColor: palette.teal,
                showTopUpCapDot: false
            )

        case .sailingHolding(let lower, let upper, let fallbackCutoff):
            let badgeColor = ecoOr(palette.sailingBlue)
            return BatteryVisualPlan(
                progressColor: arcColor(badgeColor, state.isLowPowerMode),
                outlineTinted: true,
                badge: fallbackCutoff ? .pause : .plug,
                badgeColor: badgeColor,
                limitMarkPercent: upper,
                sailingLowerPercent: lower,
                tickColor: palette.sailingBlue,
                showTopUpCapDot: false
            )

        case .chargingToLimit(let limit):
            let badgeColor = ecoOr(palette.green)
            return BatteryVisualPlan(
                progressColor: arcColor(badgeColor, state.isLowPowerMode),
                outlineTinted: true,
                badge: .bolt,
                badgeColor: badgeColor,
                limitMarkPercent: limit,
                sailingLowerPercent: nil,
                tickColor: palette.teal,
                showTopUpCapDot: false
            )

        case .sailingCharging(let lower, let upper):
            let badgeColor = ecoOr(palette.green)
            return BatteryVisualPlan(
                progressColor: arcColor(badgeColor, state.isLowPowerMode),
                outlineTinted: true,
                badge: .bolt,
                badgeColor: badgeColor,
                limitMarkPercent: upper,
                sailingLowerPercent: lower,
                tickColor: palette.sailingBlue,
                showTopUpCapDot: false
            )

        case .system:
            if state.isCharging {
                let badgeColor = ecoOr(palette.green)
                return BatteryVisualPlan(
                    progressColor: arcColor(badgeColor, state.isLowPowerMode),
                    outlineTinted: true,
                    badge: .bolt,
                    badgeColor: badgeColor,
                    limitMarkPercent: nil,
                    sailingLowerPercent: nil,
                    tickColor: palette.base,
                    showTopUpCapDot: false
                )
            }
            if state.externalConnected {
                let badgeColor = ecoOr(palette.mint)
                return BatteryVisualPlan(
                    progressColor: arcColor(badgeColor, state.isLowPowerMode),
                    outlineTinted: true,
                    badge: .plug,
                    badgeColor: badgeColor,
                    limitMarkPercent: nil,
                    sailingLowerPercent: nil,
                    tickColor: palette.base,
                    showTopUpCapDot: false
                )
            }
            if state.isLowPowerMode {
                let critical = clampedPct <= 10
                let color = critical ? palette.red : palette.yellow
                return BatteryVisualPlan(
                    progressColor: arcColor(color, true),
                    outlineTinted: true,
                    badge: critical ? .warning : .ecoLeaf,
                    badgeColor: color,
                    limitMarkPercent: nil,
                    sailingLowerPercent: nil,
                    tickColor: palette.base,
                    showTopUpCapDot: false
                )
            }
            if clampedPct <= 20 {
                return BatteryVisualPlan(
                    progressColor: arcColor(palette.red, true),
                    outlineTinted: true,
                    badge: clampedPct <= 10 ? .warning : nil,
                    badgeColor: palette.red,
                    limitMarkPercent: nil,
                    sailingLowerPercent: nil,
                    tickColor: palette.base,
                    showTopUpCapDot: false
                )
            }
            return BatteryVisualPlan(
                progressColor: palette.base,
                outlineTinted: false,
                badge: nil,
                badgeColor: palette.base,
                limitMarkPercent: nil,
                sailingLowerPercent: nil,
                tickColor: palette.base,
                showTopUpCapDot: false
            )
        }
    }

    // MARK: - Ring Style

    static let ringVolumeDotCount = 3
    /// 底部 96° 开口（138° -> 42°）按 24° 等距分布 3 个音量圆点（左 -> 下中 -> 右），与电池弧共圆。
    static let ringVolumeDotAnglesDegrees: [CGFloat] = [114.0, 90.0, 66.0]

    static func litVolumeDots(volume: Double, isMuted: Bool) -> Int {
        let clamped = StatusTrioAudioController.clampedVolume(volume)
        if isMuted || clamped <= 0.001 { return 0 }
        return max(1, min(ringVolumeDotCount, Int((clamped * Double(ringVolumeDotCount)).rounded(.up))))
    }

    private static func drawRingStyle(
        state: StatusTrioIconState,
        size: NSSize,
        palette: Palette,
        in context: CGContext
    ) {
        let s = min(size.width, size.height) / 21.0
        let center = CGPoint(x: size.width * 0.5, y: size.height * 0.515)
        let radius = 8.1 * s
        let ringWidth = max(1.45, 1.85 * s)

        // 底部开口马蹄弧：138° -> 402°（经顶部 270°），在 flipped Y-down 下正下方留出 96° 开口放 3 个等距音量圆点。
        let startAngle = CGFloat(138.0 * .pi / 180.0)
        let fullSpan = CGFloat(264.0 * .pi / 180.0)
        let endAngle = startAngle + fullSpan

        // 1. 外圈电池底轨
        context.saveGState()
        context.setLineCap(.round)
        context.setLineWidth(ringWidth)
        context.setStrokeColor(palette.muted)
        context.beginPath()
        context.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: false)
        context.strokePath()

        // 2. 外圈电池进度弧 + 限充/航行刻度 + 镂空状态徽标
        if state.hasBattery {
            let plan = resolveBatteryVisual(state: state, palette: palette)
            let clampedPct = min(100, max(0, state.batteryPercent))
            let fraction = CGFloat(clampedPct) / 100.0

            // 航行区间底色带（在进度弧下层高亮 [lower, upper]）
            if let lower = plan.sailingLowerPercent, let upper = plan.limitMarkPercent, upper > lower {
                let lowerFrac = CGFloat(min(100, max(0, lower))) / 100.0
                let upperFrac = CGFloat(min(100, max(0, upper))) / 100.0
                context.setStrokeColor(palette.sailingTrack)
                context.beginPath()
                context.addArc(
                    center: center,
                    radius: radius,
                    startAngle: startAngle + fullSpan * lowerFrac,
                    endAngle: startAngle + fullSpan * upperFrac,
                    clockwise: false
                )
                context.strokePath()
            }

            if fraction > 0.01 {
                context.setStrokeColor(plan.progressColor)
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

            // 限充/航行/放电目标刻度线（先用 .clear 切开弧线再绘制径向短线）
            var markPercents: [Int] = []
            if let lower = plan.sailingLowerPercent {
                markPercents.append(lower)
            }
            if let limit = plan.limitMarkPercent, limit < 100 {
                markPercents.append(limit)
            }
            for pct in markPercents {
                let markFrac = CGFloat(min(99, max(2, pct))) / 100.0
                let angle = startAngle + fullSpan * markFrac
                let cosA = cos(angle)
                let sinA = sin(angle)
                let rIn = radius - ringWidth * 1.0
                let rOut = radius + ringWidth * 1.0
                let p1 = CGPoint(x: center.x + rIn * cosA, y: center.y + rIn * sinA)
                let p2 = CGPoint(x: center.x + rOut * cosA, y: center.y + rOut * sinA)

                context.saveGState()
                context.setBlendMode(.clear)
                context.setLineCap(.butt)
                context.setLineWidth(max(2.0, 2.35 * s))
                context.beginPath()
                context.move(to: CGPoint(x: center.x + (radius - ringWidth * 0.7) * cosA, y: center.y + (radius - ringWidth * 0.7) * sinA))
                context.addLine(to: CGPoint(x: center.x + (radius + ringWidth * 0.7) * cosA, y: center.y + (radius + ringWidth * 0.7) * sinA))
                context.strokePath()
                context.restoreGState()

                context.saveGState()
                context.setStrokeColor(plan.tickColor)
                context.setLineCap(.round)
                context.setLineWidth(max(1.15, 1.3 * s))
                context.beginPath()
                context.move(to: p1)
                context.addLine(to: p2)
                context.strokePath()
                context.restoreGState()
            }

            // 临时充满至 100% 时在圆弧末端点亮橙色满电锚点
            if plan.showTopUpCapDot {
                let capCenter = CGPoint(
                    x: center.x + radius * cos(endAngle),
                    y: center.y + radius * sin(endAngle)
                )
                let dotR = 1.45 * s
                let dotPath = CGPath(
                    ellipseIn: CGRect(x: capCenter.x - dotR, y: capCenter.y - dotR, width: dotR * 2, height: dotR * 2),
                    transform: nil
                )
                drawWithCutoutHalo(path: dotPath, haloWidth: max(1.1, 1.25 * s), fillColor: palette.orange, in: context)
            }

            if let badge = plan.badge {
                let badgeCenter = CGPoint(x: center.x, y: center.y - radius + 0.25 * s)
                drawBatteryBadge(
                    badge,
                    at: badgeCenter,
                    scale: s * 0.95,
                    color: plan.badgeColor,
                    haloWidth: max(1.3, 1.55 * s),
                    in: context
                )
            }
        }
        context.restoreGState()

        // 3. 中心槽位：蓝牙耳机 / 以太网 / Wi-Fi 信号
        let centerOrigin = CGPoint(x: center.x, y: center.y - 0.15 * s)
        if state.isBluetoothAudioActive {
            drawBluetoothHeadphones(
                center: centerOrigin,
                scale: s * 0.90,
                color: palette.bluetoothColor,
                in: context
            )
        } else {
            drawConnectivitySymbol(
                kind: state.connectionKind,
                signalBars: state.signalBars,
                center: centerOrigin,
                scale: s * 0.90,
                palette: palette,
                in: context
            )
        }

        // 4. 底部开口 3 点音量指示（与电池弧共圆）
        drawBottomVolumeDots(
            volume: state.volume,
            isMuted: state.isOutputMuted,
            isBluetoothAudio: state.isBluetoothAudioActive,
            center: center,
            radius: radius,
            dotRadius: ringWidth * 0.54,
            palette: palette,
            in: context
        )
    }

    private static func drawBottomVolumeDots(
        volume: Double,
        isMuted: Bool,
        isBluetoothAudio: Bool,
        center: CGPoint,
        radius: CGFloat,
        dotRadius: CGFloat,
        palette: Palette,
        in context: CGContext
    ) {
        let litDots = litVolumeDots(volume: volume, isMuted: isMuted)
        let activeColor: CGColor = isBluetoothAudio ? palette.bluetoothColor : palette.base

        for (index, deg) in ringVolumeDotAnglesDegrees.enumerated() {
            let rad = deg * .pi / 180.0
            let cx = center.x + radius * cos(rad)
            let cy = center.y + radius * sin(rad)
            context.setFillColor(index < litDots ? activeColor : palette.muted)
            context.fillEllipse(in: CGRect(x: cx - dotRadius, y: cy - dotRadius, width: dotRadius * 2, height: dotRadius * 2))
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
            slotCentersX = [size.width * 0.20, size.width * 0.47, size.width * 0.765]
        } else {
            slotCentersX = [size.width * 0.30, size.width * 0.70]
        }

        // 槽 1：网络或蓝牙音频
        let slot1 = CGPoint(x: slotCentersX[0], y: midY)
        if state.isBluetoothAudioActive {
            drawBluetoothHeadphones(center: slot1, scale: s * 0.86, color: palette.bluetoothColor, in: context)
        } else {
            drawConnectivitySymbol(
                kind: state.connectionKind,
                signalBars: state.signalBars,
                center: slot1,
                scale: s * 0.86,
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
            scale: s * 0.88,
            palette: palette,
            in: context
        )

        // 槽 3：迷你横向电池
        if state.hasBattery, slotCentersX.count > 2 {
            let plan = resolveBatteryVisual(state: state, palette: palette)
            drawMiniBattery(
                percent: state.batteryPercent,
                plan: plan,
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
            let dotColor: CGColor
            switch kind {
            case .wifi:
                dotColor = palette.base
            case .disconnected:
                dotColor = palette.disconnectedDotColor
            case .wifiOff, .ethernet:
                dotColor = palette.muted
            }
            context.setFillColor(dotColor)
            context.fillEllipse(in: CGRect(x: dotCenter.x - dotR, y: dotCenter.y - dotR, width: dotR * 2, height: dotR * 2))

            if kind == .wifiOff {
                let slash = CGMutablePath()
                slash.move(to: CGPoint(x: center.x - 4.0 * s, y: center.y + 3.2 * s))
                slash.addLine(to: CGPoint(x: center.x + 4.0 * s, y: center.y - 3.6 * s))

                context.saveGState()
                context.setBlendMode(.clear)
                context.setLineWidth(max(2.0, 2.3 * s))
                context.addPath(slash)
                context.strokePath()
                context.restoreGState()

                context.setStrokeColor(palette.wifiOffSlashColor)
                context.setLineWidth(max(1.05, 1.2 * s))
                context.addPath(slash)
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
        let activeColor: CGColor = isBluetoothAudio ? palette.bluetoothColor : palette.base
        let speakerColor: CGColor = mutedNow ? palette.muted : activeColor

        context.saveGState()
        context.setFillColor(speakerColor)
        context.setStrokeColor(speakerColor)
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

        let waves = mutedNow ? 0 : (clamped >= 0.55 ? 2 : 1)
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
        context.restoreGState()
    }

    private static func drawMiniBattery(
        percent: Int,
        plan: BatteryVisualPlan,
        center: CGPoint,
        scale s: CGFloat,
        palette: Palette,
        in context: CGContext
    ) {
        let clampedPct = min(100, max(0, percent))
        let w = 11.0 * s
        let h = 6.4 * s
        let body = CGRect(x: center.x - w * 0.5 - 0.55 * s, y: center.y - h * 0.5, width: w, height: h)

        context.saveGState()
        let outlineColor = (palette.isSemantic && plan.outlineTinted) ? plan.progressColor : palette.base
        context.setStrokeColor(outlineColor)
        context.setLineWidth(max(0.95, 1.05 * s))
        context.addPath(CGPath(roundedRect: body, cornerWidth: 1.7 * s, cornerHeight: 1.7 * s, transform: nil))
        context.strokePath()

        // 电池正极凸起（临时充满至 100% 时用橙色高亮）
        let capColor: CGColor = plan.showTopUpCapDot
            ? palette.orange
            : ((palette.isSemantic && plan.outlineTinted) ? plan.progressColor : palette.muted)
        context.setFillColor(capColor)
        let cap = CGRect(x: body.maxX + 0.5 * s, y: center.y - 1.45 * s, width: 1.15 * s, height: 2.9 * s)
        fillRoundedRect(cap, radius: 0.5 * s, in: context)

        let innerRect = CGRect(
            x: body.minX + 1.35 * s,
            y: body.minY + 1.35 * s,
            width: max(1, body.width - 2.7 * s),
            height: max(1, body.height - 2.7 * s)
        )

        // 航行区间底色带
        if let lower = plan.sailingLowerPercent, let upper = plan.limitMarkPercent, upper > lower {
            let lowerFrac = CGFloat(min(100, max(0, lower))) / 100.0
            let upperFrac = CGFloat(min(100, max(0, upper))) / 100.0
            let bandX = innerRect.minX + innerRect.width * lowerFrac
            let bandW = max(1.0 * s, innerRect.width * (upperFrac - lowerFrac))
            context.setFillColor(palette.sailingTrack)
            fillRoundedRect(
                CGRect(x: bandX, y: innerRect.minY, width: bandW, height: innerRect.height),
                radius: 0.5 * s,
                in: context
            )
        }

        // 电量填充条
        let fillW = innerRect.width * CGFloat(clampedPct) / 100.0
        if fillW > 0.2 {
            context.setFillColor(plan.progressColor)
            let fillRect = CGRect(
                x: innerRect.minX,
                y: innerRect.minY,
                width: max(1.0 * s, fillW),
                height: innerRect.height
            )
            fillRoundedRect(fillRect, radius: 0.7 * s, in: context)
        }

        // 限充/航行/放电目标竖线刻度
        var markPercents: [Int] = []
        if let lower = plan.sailingLowerPercent {
            markPercents.append(lower)
        }
        if let limit = plan.limitMarkPercent, limit < 100 {
            markPercents.append(limit)
        }
        for pct in markPercents {
            let markFrac = CGFloat(min(98, max(5, pct))) / 100.0
            let tickX = innerRect.minX + innerRect.width * markFrac
            context.saveGState()
            context.setBlendMode(.clear)
            context.fill(CGRect(x: tickX - 0.85 * s, y: innerRect.minY - 0.3 * s, width: 1.7 * s, height: innerRect.height + 0.6 * s))
            context.restoreGState()

            context.setFillColor(plan.tickColor)
            fillRoundedRect(
                CGRect(x: tickX - 0.48 * s, y: body.minY + 0.65 * s, width: 0.96 * s, height: body.height - 1.3 * s),
                radius: 0.45 * s,
                in: context
            )
        }

        if let badge = plan.badge {
            drawBatteryBadge(
                badge,
                at: CGPoint(x: body.midX, y: body.midY),
                scale: s * 0.80,
                color: plan.badgeColor,
                haloWidth: max(1.15, 1.35 * s),
                in: context
            )
        }
        context.restoreGState()
    }

    // MARK: - Battery Badges (Cutout Halo Vector Paths)

    private static func drawBatteryBadge(
        _ kind: BatteryBadgeKind,
        at center: CGPoint,
        scale s: CGFloat,
        color: CGColor,
        haloWidth: CGFloat,
        in context: CGContext
    ) {
        let path = makeBatteryBadgePath(kind: kind, center: center, scale: s)
        drawWithCutoutHalo(path: path, haloWidth: haloWidth, fillColor: color, in: context)

        if kind == .ecoLeaf {
            // 叶片中脉用极细透明切口强化轮廓，即使在单色模式下也一目了然
            context.saveGState()
            context.setBlendMode(.clear)
            context.setLineCap(.round)
            context.setLineWidth(max(0.55, 0.62 * s))
            context.beginPath()
            context.move(to: CGPoint(x: center.x - 1.05 * s, y: center.y + 1.05 * s))
            context.addLine(to: CGPoint(x: center.x + 0.75 * s, y: center.y - 0.75 * s))
            context.strokePath()
            context.restoreGState()
        }
    }

    private static func makeBatteryBadgePath(
        kind: BatteryBadgeKind,
        center: CGPoint,
        scale s: CGFloat
    ) -> CGPath {
        let path = CGMutablePath()
        switch kind {
        case .bolt:
            path.move(to: CGPoint(x: center.x + 0.55 * s, y: center.y - 2.45 * s))
            path.addLine(to: CGPoint(x: center.x - 1.65 * s, y: center.y + 0.20 * s))
            path.addLine(to: CGPoint(x: center.x - 0.10 * s, y: center.y + 0.20 * s))
            path.addLine(to: CGPoint(x: center.x - 0.55 * s, y: center.y + 2.45 * s))
            path.addLine(to: CGPoint(x: center.x + 1.65 * s, y: center.y - 0.20 * s))
            path.addLine(to: CGPoint(x: center.x + 0.10 * s, y: center.y - 0.20 * s))
            path.closeSubpath()

        case .plug:
            let leftProng = CGRect(x: center.x - 1.35 * s, y: center.y - 2.35 * s, width: 0.78 * s, height: 1.45 * s)
            let rightProng = CGRect(x: center.x + 0.57 * s, y: center.y - 2.35 * s, width: 0.78 * s, height: 1.45 * s)
            let head = CGRect(x: center.x - 1.85 * s, y: center.y - 1.00 * s, width: 3.70 * s, height: 2.15 * s)
            let stem = CGRect(x: center.x - 0.52 * s, y: center.y + 1.00 * s, width: 1.04 * s, height: 1.35 * s)
            path.addRoundedRect(in: leftProng, cornerWidth: 0.35 * s, cornerHeight: 0.35 * s)
            path.addRoundedRect(in: rightProng, cornerWidth: 0.35 * s, cornerHeight: 0.35 * s)
            path.addRoundedRect(in: head, cornerWidth: 0.70 * s, cornerHeight: 0.70 * s)
            path.addRoundedRect(in: stem, cornerWidth: 0.40 * s, cornerHeight: 0.40 * s)

        case .pause:
            let leftBar = CGRect(x: center.x - 1.45 * s, y: center.y - 1.95 * s, width: 1.05 * s, height: 3.90 * s)
            let rightBar = CGRect(x: center.x + 0.40 * s, y: center.y - 1.95 * s, width: 1.05 * s, height: 3.90 * s)
            path.addRoundedRect(in: leftBar, cornerWidth: 0.45 * s, cornerHeight: 0.45 * s)
            path.addRoundedRect(in: rightBar, cornerWidth: 0.45 * s, cornerHeight: 0.45 * s)

        case .dischargeDown:
            path.move(to: CGPoint(x: center.x - 0.58 * s, y: center.y - 2.35 * s))
            path.addLine(to: CGPoint(x: center.x + 0.58 * s, y: center.y - 2.35 * s))
            path.addLine(to: CGPoint(x: center.x + 0.58 * s, y: center.y + 0.05 * s))
            path.addLine(to: CGPoint(x: center.x + 1.85 * s, y: center.y + 0.05 * s))
            path.addLine(to: CGPoint(x: center.x, y: center.y + 2.35 * s))
            path.addLine(to: CGPoint(x: center.x - 1.85 * s, y: center.y + 0.05 * s))
            path.addLine(to: CGPoint(x: center.x - 0.58 * s, y: center.y + 0.05 * s))
            path.closeSubpath()

        case .ecoLeaf:
            let base = CGPoint(x: center.x - 1.75 * s, y: center.y + 1.75 * s)
            let tip = CGPoint(x: center.x + 2.05 * s, y: center.y - 2.05 * s)
            path.move(to: base)
            path.addCurve(
                to: tip,
                control1: CGPoint(x: center.x - 2.15 * s, y: center.y - 1.15 * s),
                control2: CGPoint(x: center.x - 0.15 * s, y: center.y - 2.20 * s)
            )
            path.addCurve(
                to: base,
                control1: CGPoint(x: center.x + 2.20 * s, y: center.y + 0.15 * s),
                control2: CGPoint(x: center.x + 1.15 * s, y: center.y + 2.15 * s)
            )
            path.closeSubpath()

        case .warning:
            let bar = CGRect(x: center.x - 0.62 * s, y: center.y - 2.40 * s, width: 1.24 * s, height: 2.95 * s)
            let dot = CGRect(x: center.x - 0.65 * s, y: center.y + 1.15 * s, width: 1.30 * s, height: 1.30 * s)
            path.addRoundedRect(in: bar, cornerWidth: 0.62 * s, cornerHeight: 0.62 * s)
            path.addRoundedRect(in: dot, cornerWidth: 0.65 * s, cornerHeight: 0.65 * s)
        }
        return path
    }

    private static func drawWithCutoutHalo(
        path: CGPath,
        haloWidth: CGFloat,
        fillColor: CGColor,
        in context: CGContext
    ) {
        context.saveGState()
        context.setBlendMode(.clear)
        context.setLineJoin(.round)
        context.setLineCap(.round)
        context.setLineWidth(haloWidth)
        context.addPath(path)
        context.drawPath(using: .fillStroke)
        context.restoreGState()

        context.saveGState()
        context.setFillColor(fillColor)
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
