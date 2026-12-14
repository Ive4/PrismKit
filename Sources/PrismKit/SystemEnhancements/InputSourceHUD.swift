// SPDX-License-Identifier: MIT

import AppKit
import ApplicationServices

/// 在输入光标附近（或无法获取光标时退回鼠标指针旁）显示极简输入法状态浮标。
@MainActor
enum InputSourceHUD {
    static func show(badge: String) {
        guard !badge.isEmpty else { return }
        let anchor = preferredAnchor()
        EnhancementHUD.shared.show(symbol: "globe", text: badge, at: anchor, duration: 0.85)
    }

    static func preferredAnchor() -> NSPoint {
        if AXIsProcessTrusted(), let caret = focusedCaretRect() {
            let screen = WindowPlacement.pointerScreen(at: caret.origin)
            let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let pillHeight: CGFloat = 30
            let gap: CGFloat = 6
            if caret.minY - gap - pillHeight >= visible.minY + 8 {
                return NSPoint(x: caret.minX + 4, y: caret.minY - gap)
            }
            return NSPoint(x: caret.minX + 4, y: caret.maxY + gap + pillHeight)
        }
        let mouse = NSEvent.mouseLocation
        return NSPoint(x: mouse.x + 14, y: mouse.y - 12)
    }

    /// 通过辅助功能接口查询当前焦点文本框的光标矩形（AppKit 屏幕左下角坐标）。
    /// 未授权或应用无响应时设置短超时（60ms）并安全退回 nil。
    static func focusedCaretRect() -> NSRect? {
        guard AXIsProcessTrusted() else { return nil }
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.06)

        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focusedRef,
              CFGetTypeID(focusedRef) == AXUIElementGetTypeID()
        else { return nil }

        let element = focusedRef as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.06)

        guard let primary = NSScreen.screens.first(where: { $0.frame.origin == .zero }) ?? NSScreen.main,
              let selected: CFRange = element.axValue(kAXSelectedTextRangeAttribute, type: .cfRange),
              selected.location >= 0,
              selected.length >= 0,
              selected.location < Int.max - selected.length
        else { return nil }

        let end = selected.location + selected.length
        let rect: CGRect
        let x: CGFloat
        if let insertion = bounds(of: CFRange(location: end, length: 0), in: element) {
            rect = insertion
            x = insertion.minX
        } else if let next = bounds(of: CFRange(location: end, length: 1), in: element) {
            rect = next
            x = next.minX
        } else if end > 0, let previous = bounds(of: CFRange(location: end - 1, length: 1), in: element) {
            rect = previous
            x = previous.maxX
        } else {
            return nil
        }

        // 部分 Electron/网页控件在无可见光标时会返回左上角 (0, 0) 占位，忽略后退回鼠标位置。
        if rect.minX == 0 && rect.minY == 0 {
            return nil
        }

        // AX 坐标原点在主屏幕左上角且 y 向下，翻转到 AppKit 屏幕左下角坐标系。
        let flippedY = primary.frame.maxY - rect.maxY
        return NSRect(x: x, y: flippedY, width: max(1, rect.width), height: rect.height)
    }

    private static func bounds(of range: CFRange, in element: AXUIElement) -> CGRect? {
        var range = range
        guard let parameter = AXValueCreate(.cfRange, &range) else { return nil }
        var boundsValue: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            parameter,
            &boundsValue
        ) == .success,
            let boundsValue,
            CFGetTypeID(boundsValue) == AXValueGetTypeID()
        else { return nil }

        var rect = CGRect.zero
        guard AXValueGetValue(boundsValue as! AXValue, .cgRect, &rect),
              rect.minX.isFinite, rect.maxX.isFinite,
              rect.minY.isFinite, rect.maxY.isFinite,
              rect.height > 0, rect.height < 500
        else { return nil }
        return rect
    }
}
