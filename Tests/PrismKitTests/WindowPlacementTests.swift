// SPDX-License-Identifier: MIT

import AppKit
import CoreGraphics
import Testing
@testable import PrismKit

@Suite("窗口多屏定位")
struct WindowPlacementTests {
    @Test func recentersOnAnOffsetDisplayWithoutChangingSize() {
        let frame = CGRect(x: 400, y: 300, width: 720, height: 580)
        let area = CGRect(x: -1280, y: 320, width: 1280, height: 670)
        let result = WindowPlacement.fittedFrame(frame, in: area, centered: true)
        #expect(result.size == frame.size)
        #expect(result.midX == area.midX && result.midY == area.midY)
    }

    @Test func preservesReachablePositionsAndFitsWindowsInsideSmallerWorkAreas() {
        let area = CGRect(x: 0, y: -700, width: 800, height: 660)
        let inside = CGRect(x: 22, y: -650, width: 740, height: 540)
        #expect(WindowPlacement.fittedFrame(inside, in: area, centered: false) == inside)

        let hangingOff = CGRect(x: 100, y: -560, width: 740, height: 540)
        let clamped = WindowPlacement.fittedFrame(hangingOff, in: area, centered: false)
        #expect(clamped.size == hangingOff.size)
        #expect(clamped.maxX == area.maxX && clamped.maxY == area.maxY)

        let oversized = CGRect(x: -80, y: -770, width: 900, height: 730)
        #expect(WindowPlacement.fittedFrame(oversized, in: area, centered: false) == area)
    }

    @MainActor @Test func standaloneWindowCoordinatorProtectsRegisteredWindows() {
        let coord = StandaloneWindowCoordinator.shared
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.hidesOnDeactivate = true
        win.canHide = true

        coord.register(win)
        #expect(!win.hidesOnDeactivate)
        #expect(!win.canHide)
        #expect(!win.isReleasedWhenClosed)
        #expect(win.collectionBehavior.contains(.moveToActiveSpace))
        #expect(coord.activeWindows.contains(where: { $0 === win }))

        coord.unregister(win)
        #expect(!coord.activeWindows.contains(where: { $0 === win }))
    }

    @MainActor @Test func aiSessionWindowDefaultSizeUsesHarmoniousAspectRatio() {
        let screens: [CGRect] = [
            CGRect(x: 0, y: 0, width: 1512, height: 915),
            CGRect(x: 0, y: 0, width: 1728, height: 1040),
            CGRect(x: 0, y: 0, width: 1280, height: 730),
        ]
        for visibleFrame in screens {
            let size = AISessionWindowController.defaultContentSize(for: visibleFrame)
            #expect(size.width >= AISessionWindowController.minWindowSize.width)
            #expect(size.height >= AISessionWindowController.minWindowSize.height)
            #expect(size.width <= visibleFrame.width)
            #expect(size.height <= visibleFrame.height)
            let aspect = size.width / size.height
            #expect(aspect >= 1.5 && aspect <= 1.65)
        }

        let fallback = AISessionWindowController.defaultContentSize(for: nil)
        #expect(fallback.width >= AISessionWindowController.minWindowSize.width)
        #expect(fallback.height >= AISessionWindowController.minWindowSize.height)
        let fallbackAspect = fallback.width / fallback.height
        #expect(fallbackAspect >= 1.5 && fallbackAspect <= 1.65)
    }
}
