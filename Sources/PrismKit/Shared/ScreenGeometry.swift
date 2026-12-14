// SPDX-License-Identifier: MIT

import AppKit
import ApplicationServices

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError

extension AXUIElement {
    var windowID: CGWindowID? {
        var id: CGWindowID = 0
        return _AXUIElementGetWindow(self, &id) == .success && id != 0 ? id : nil
    }

    func value<T>(_ attribute: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, attribute as CFString, &value) == .success else { return nil }
        return value as? T
    }

    /// 严格检查 CFTypeID 后再转为 AXUIElement（Swift 5 对 __NSCFType 动态转换不区分不同 CF 类型）。
    func axElement(_ attribute: String) -> AXUIElement? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, attribute as CFString, &raw) == .success,
              let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }

    func axElements(_ attribute: String) -> [AXUIElement] {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, attribute as CFString, &raw) == .success,
              let array = raw as? [AnyObject] else { return [] }
        let expected = AXUIElementGetTypeID()
        return array.compactMap { item -> AXUIElement? in
            let ref: CFTypeRef = item
            guard CFGetTypeID(ref) == expected else { return nil }
            return (ref as! AXUIElement)
        }
    }

    func string(_ attribute: String) -> String? { value(attribute) }

    func axValue<T>(_ attribute: String, type: AXValueType) -> T? {
        guard let raw: CFTypeRef = value(attribute), CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        let axValue = raw as! AXValue
        guard AXValueGetType(axValue) == type else { return nil }
        let pointer = UnsafeMutablePointer<T>.allocate(capacity: 1)
        defer { pointer.deallocate() }
        return AXValueGetValue(axValue, type, pointer) ? pointer.pointee : nil
    }
}

/// 屏幕的位置换成 AX 坐标，排好顺序。
enum ScreenGeometry {
    struct Screen: Equatable {
        let id: CGDirectDisplayID
        /// 整块屏幕（含菜单栏）
        let frame: CGRect
        /// 去掉菜单栏和程序坞的可用区域
        let area: CGRect
    }

    /// 所有屏幕，从左到右（左右一样时从上到下）
    static func screens() -> [Screen] {
        guard let primary = NSScreen.screens.first else { return [] }
        let height = primary.frame.maxY
        func flip(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
        }
        return NSScreen.screens
            .map { Screen(id: ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0,
                          frame: flip($0.frame), area: flip($0.visibleFrame)) }
            .sorted { $0.frame.minX != $1.frame.minX ? $0.frame.minX < $1.frame.minX : $0.frame.minY < $1.frame.minY }
    }

    /// AX 坐标换成 AppKit 坐标（原点在主屏幕左下角，y 向上），用来摆放本程序的窗口
    static func appKitRect(_ rect: CGRect) -> CGRect {
        let height = NSScreen.screens.first?.frame.maxY ?? 0
        return CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
    }

    static func axPoint(_ point: NSPoint) -> CGPoint {
        CGPoint(x: point.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - point.y)
    }
}
