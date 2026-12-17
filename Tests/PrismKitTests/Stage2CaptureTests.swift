// SPDX-License-Identifier: MIT

import AppKit
import CoreImage
import Testing
@testable import PrismKit

@Suite("第二阶段截图与贴图增强")
struct Stage2CaptureTests {
    private func solidImage(width: Int, height: Int, r: CGFloat = 0.2, g: CGFloat = 0.5, b: CGFloat = 0.9) throws -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(ctx.makeImage())
    }

    @Test func sensitiveRangesDetectsChineseIDBankCardsTokensAndIPv4WithStrictChecksums() {
        let validLine = [
            "手机 +86 138-0013-8000",
            "邮箱 dev.ops+tag@example.com",
            "身份证 11010519491231002X",
            "卡号1 4111111111111111",
            "卡号2 6222 0202 0001 1234",
            "卡号3 6228-4800-1234-5678-903",
            "OpenAI sk-proj-AbCdEf1234567890XYZ",
            "GitHub ghp_1234567890abcdefghij1234",
            "AWS AKIAIOSFODNN7EXAMPLE",
            "Slack xoxb-1234567890-abcdef1234",
            "JWT eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U",
            "内网 http://192.168.1.100:8080/health",
        ].joined(separator: " | ")

        let detected = CaptureRedaction.sensitiveRanges(in: validLine).map { String(validLine[$0]) }
        #expect(detected == [
            "+86 138-0013-8000",
            "dev.ops+tag@example.com",
            "11010519491231002X",
            "4111111111111111",
            "6222 0202 0001 1234",
            "6228-4800-1234-5678-903",
            "sk-proj-AbCdEf1234567890XYZ",
            "ghp_1234567890abcdefghij1234",
            "AKIAIOSFODNN7EXAMPLE",
            "xoxb-1234567890-abcdef1234",
            "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U",
            "192.168.1.100",
        ])

        let invalidSamples = [
            "坏校验身份证 110105194912310021",
            "坏日期身份证 110101199002307635",
            "零开头身份证 01010519491231002X",
            "坏Luhn卡号 4111111111111112",
            "坏Luhn卡号2 6222 0202 0001 1235",
            "全零卡号 0000 0000 0000 0000",
            "非法IP 256.1.1.1",
            "前导零IP 192.168.01.1",
            "版本号 v1.2.3.4",
            "安装包 PrismKit-1.2.3.4.dmg",
            "五段数字 1.2.3.4.5",
        ].joined(separator: " | ")

        #expect(CaptureRedaction.sensitiveRanges(in: invalidSamples).isEmpty)
    }

    @Test func barcodeRecognizesGeneratedQRCodeAndValidatesWebURL() throws {
        let payload = "https://prismkit.example/docs?tab=capture"
        let filter = try #require(CIFilter(name: "CIQRCodeGenerator"))
        filter.setValue(Data(payload.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        let ciImage = try #require(filter.outputImage)
        let transformed = ciImage.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let ciContext = CIContext()
        let qrCG = try #require(ciContext.createCGImage(transformed, from: transformed.extent))

        // 增加白色静区边框，确保 Vision 稳定识别。
        let pad = 24
        let canvasW = qrCG.width + pad * 2
        let canvasH = qrCG.height + pad * 2
        let ctx = try #require(CGContext(
            data: nil, width: canvasW, height: canvasH, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: canvasW, height: canvasH))
        ctx.interpolationQuality = .none
        ctx.draw(qrCG, in: CGRect(x: pad, y: pad, width: qrCG.width, height: qrCG.height))
        let sheet = try #require(ctx.makeImage())

        let results = CaptureBarcode.recognizeInProcess(in: sheet)
        let first = try #require(results.first)
        #expect(first.payload == payload)
        #expect(first.isWebURL)
        #expect(!first.boundingBox.isEmpty)

        #expect(CaptureBarcode.recognize(in: sheet, isCancelled: { true }).isEmpty)
        #expect(CaptureBarcode.isWebURL("https://example.com/a"))
        #expect(CaptureBarcode.isWebURL("http://localhost:8080"))
        #expect(!CaptureBarcode.isWebURL("ftp://example.com"))
        #expect(!CaptureBarcode.isWebURL("https://"))
        #expect(!CaptureBarcode.isWebURL("plain text"))
    }

    @Test func beautifierRendersExpectedPaddingAspectRatioAndDimensionCap() throws {
        let source = try solidImage(width: 400, height: 200, r: 0.15, g: 0.45, b: 0.92)
        let auto = try #require(CaptureBeautifier.render(source, preset: .macOS, aspect: .auto, paddingRatio: 0.1))
        #expect(auto.width == 480 && auto.height == 280)

        let wide = try #require(CaptureBeautifier.render(source, preset: .sunset, aspect: .ratio16x9, paddingRatio: 0.08))
        let wideRatio = CGFloat(wide.width) / CGFloat(wide.height)
        #expect(abs(wideRatio - 16.0 / 9.0) < 0.02)
        #expect(wide.width >= 400 && wide.height >= 200)

        let square = try #require(CaptureBeautifier.render(source, preset: .adaptive, aspect: .square, paddingRatio: 0.08))
        #expect(square.width == square.height && square.width >= 400)

        let huge = try solidImage(width: 7000, height: 1000)
        let capped = try #require(CaptureBeautifier.render(huge, preset: .graphite, aspect: .auto, paddingRatio: 0.08))
        #expect(max(capped.width, capped.height) <= Int(CaptureBeautifier.maxDimension))
    }

    @Test func rulerMeasuresExactPixelSpansAndLogicalPointsOnSyntheticBox() throws {
        let width = 200
        let height = 160
        let ctx = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // CGContext y=20..80 对应 CGImage 像素顶起坐标 y=80..<140（高 60，非对称以校验 Y 方向）。
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 40, y: 20, width: 100, height: 60))
        let image = try #require(ctx.makeImage())

        let m = try #require(CaptureRuler.measure(at: CGPoint(x: 90, y: 100), in: image, scale: 2.0))
        #expect(m.left == 50)
        #expect(m.right == 49)
        #expect(m.horizontalPx == 100)
        #expect(m.horizontalPt == 50)
        #expect(m.up == 20)
        #expect(m.down == 39)
        #expect(m.verticalPx == 60)
        #expect(m.verticalPt == 30)
        #expect(m.horizontalSegment.0 == CGPoint(x: 40, y: 100.5))
        #expect(m.horizontalSegment.1 == CGPoint(x: 140, y: 100.5))
        #expect(m.verticalSegment.0 == CGPoint(x: 90.5, y: 80))
        #expect(m.verticalSegment.1 == CGPoint(x: 90.5, y: 140))

        #expect(CaptureRuler.measure(at: CGPoint(x: -1, y: 10), in: image, scale: 2.0) == nil)
        #expect(CaptureRuler.measure(at: CGPoint(x: 200, y: 10), in: image, scale: 2.0) == nil)
    }

    @Test func captureImageDownscalesToLogical1xAndLeaves1xUnchanged() throws {
        let retina = try solidImage(width: 800, height: 600)
        let scaled = try #require(CaptureImage.downscaledToLogical1x(retina, scale: 2.0))
        #expect(scaled.width == 400 && scaled.height == 300)

        let unchanged = try #require(CaptureImage.downscaledToLogical1x(retina, scale: 1.0))
        #expect(unchanged === retina)
    }

    @Test func areaRecorderSizesAndGIFEncodingWorkCleanly() throws {
        let mp4Size = AreaRecorder.mp4PixelSize(width: 4001, height: 2001)
        #expect(max(mp4Size.width, mp4Size.height) <= AreaRecorder.mp4MaxDimension)
        #expect(mp4Size.width % 2 == 0 && mp4Size.height % 2 == 0)

        let gifSize = AreaRecorder.gifPixelSize(width: 2880, height: 1800)
        #expect(max(gifSize.width, gifSize.height) <= AreaRecorder.gifMaxDimension)
        #expect(gifSize.width % 2 == 0 && gifSize.height % 2 == 0)

        let frame1 = try solidImage(width: 64, height: 48, r: 0.9, g: 0.2, b: 0.2)
        let frame2 = try solidImage(width: 64, height: 48, r: 0.2, g: 0.2, b: 0.9)
        let gifData = try #require(AreaRecorder.encodeGIF(frames: [frame1, frame2], fps: 12))
        #expect(gifData.starts(with: Data("GIF8".utf8)))
    }

    @MainActor
    @Test func screenPinsToggleAllVisibilityHidesAndRestoresPanels() throws {
        _ = NSApplication.shared
        let pins = ScreenPins()
        #expect(!pins.toggleAllVisibility())
        #expect(!pins.arePinsHidden)

        let cg = try solidImage(width: 120, height: 80)
        let png = try #require(CaptureImage.pngData(cg))
        let picture = try #require(PinPicture(cgImage: cg, png: png))
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        let panel = try #require(pins.show(picture, at: CGRect(x: -16000, y: -16000, width: 120, height: 80), pasteboard: pb))
        defer { pins.closeAll() }
        #expect(panel.isVisible)
        #expect(pins.toggleAllVisibility() == true)
        #expect(pins.arePinsHidden && !panel.isVisible)
        #expect(pins.toggleAllVisibility() == false)
        #expect(!pins.arePinsHidden && panel.isVisible)
    }

    @Test func recordingConfigDefaultsClampingAndLegacyMigration() throws {
        let empty = try JSONDecoder().decode(RecordingConfig.self, from: Data("{}".utf8))
        #expect(empty == RecordingConfig())
        #expect(empty.enabled == true)
        #expect(empty.shortcut == nil)
        #expect(empty.defaultFormat == .mp4)
        #expect(empty.saveDirectory == "")
        #expect(empty.showsCursor == true)
        #expect(empty.mp4FPS == 30)
        #expect(empty.gifFPS == 12)
        #expect(empty.gifMaxDuration == 60)

        let rawOutOfRange = Data(#"""
        {
            "enabled": true,
            "defaultFormat": "gif",
            "saveDirectory": "/tmp/recordings",
            "showsCursor": false,
            "mp4FPS": 48,
            "gifFPS": 24,
            "gifMaxDuration": 5
        }
        """#.utf8)
        let clamped = try JSONDecoder().decode(RecordingConfig.self, from: rawOutOfRange)
        #expect(clamped.defaultFormat == .gif)
        #expect(clamped.saveDirectory == "/tmp/recordings")
        #expect(clamped.showsCursor == false)
        #expect(clamped.mp4FPS == 60)
        #expect(clamped.gifFPS == 15)
        #expect(clamped.gifMaxDuration == 30)

        let lowRaw = Data(#"{"mp4FPS": 12, "gifFPS": 1, "gifMaxDuration": 999}"#.utf8)
        let clampedLow = try JSONDecoder().decode(RecordingConfig.self, from: lowRaw)
        #expect(clampedLow.mp4FPS == 30)
        #expect(clampedLow.gifFPS == 10)
        #expect(clampedLow.gifMaxDuration == 120)

        var custom = RecordingConfig()
        custom.enabled = false
        custom.shortcut = WinShortcut(keyCode: KeyCode.r, modifiers: [.ctrl, .shift])
        custom.defaultFormat = .gif
        custom.saveDirectory = "/tmp/prism-rec"
        custom.showsCursor = false
        custom.mp4FPS = 60
        custom.gifFPS = 15
        custom.gifMaxDuration = 120
        let roundTripped = try JSONDecoder().decode(RecordingConfig.self, from: JSONEncoder().encode(custom))
        #expect(roundTripped == custom)

        // 旧配置只有 capture.enableAreaRecording=false 且缺少 recording 键时，自动迁移到 recording.enabled=false。
        let legacyDisabledJSON = Data(#"{"capture": {"enableAreaRecording": false}}"#.utf8)
        let migrated = try JSONDecoder().decode(AppConfig.self, from: legacyDisabledJSON)
        #expect(migrated.capture.enableAreaRecording == false)
        #expect(migrated.recording.enabled == false)

        // 若已存在显式 recording 键，则优先使用 recording.enabled。
        let explicitJSON = Data(#"{"capture": {"enableAreaRecording": false}, "recording": {"enabled": true}}"#.utf8)
        let explicit = try JSONDecoder().decode(AppConfig.self, from: explicitJSON)
        #expect(explicit.capture.enableAreaRecording == false)
        #expect(explicit.recording.enabled == true)
    }

    @MainActor
    @Test func areaRecorderPresentFullscreenAndControllerLifecycle() throws {
        _ = NSApplication.shared
        let recorder = AreaRecorder.shared
        recorder.cancelIfRecording()
        defer { recorder.cancelIfRecording() }

        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let full = try #require(AreaRecordingRegion.fullscreen(for: screen))
            #expect(full.screen == screen.frame)
            #expect(full.area == screen.frame)
            #expect(full.source == CGRect(origin: .zero, size: screen.frame.size))
            #expect(full.width >= 2 && full.height >= 2)
        }

        let syntheticRegion = AreaRecordingRegion(
            display: 1,
            screen: CGRect(x: -16000, y: -16000, width: 800, height: 600),
            area: CGRect(x: -15900, y: -15900, width: 320, height: 240),
            source: CGRect(x: 100, y: 120, width: 320, height: 240),
            width: 640,
            height: 480
        )
        var config = RecordingConfig()
        config.defaultFormat = .gif
        config.showsCursor = false
        config.mp4FPS = 60
        config.gifFPS = 15
        config.gifMaxDuration = 120

        recorder.present(region: syntheticRegion, config: config)
        #expect(recorder.phase == .ready)
        #expect(recorder.format == .gif)
        #expect(recorder.showsCursor == false)
        #expect(recorder.mp4FPS == 60)
        #expect(recorder.gifFPSValue == 15)
        #expect(recorder.gifMaxDurationValue == 120)

        var areaSelections = 0
        var activeConfig = config
        let controller = ScreenRecorderController(
            recorder: recorder,
            recordingConfig: { activeConfig },
            onStartAreaSelection: { areaSelections += 1 },
            screensProvider: { [] },
            hasScreenCaptureAccess: { true }
        )
        var disabled = RecordingConfig()
        disabled.enabled = false
        controller.applyConfig(disabled)
        #expect(recorder.phase == .idle)

        controller.present(region: syntheticRegion)
        #expect(recorder.phase == .ready)

        activeConfig.enabled = false
        controller.startAreaRecording()
        #expect(areaSelections == 0)

        activeConfig.enabled = true
        controller.startAreaRecording()
        #expect(recorder.phase == .idle)
        #expect(areaSelections == 1)
    }

    @Test(arguments: KeyboardLayoutKind.allCases)
    func keyMapperHandlesRecordingScrollAndColorPickerShortcuts(layout: KeyboardLayoutKind) {
        var kb = KeyboardConfig()
        kb.layout = layout
        let mapper = KeyMapper(config: kb)

        let scroll = WinShortcut(keyCode: KeyCode.l, modifiers: [.ctrl, .alt])
        let picker = WinShortcut(keyCode: KeyCode.k, modifiers: [.ctrl, .alt])
        let recording = WinShortcut(keyCode: KeyCode.r, modifiers: [.ctrl, .shift])

        let scrollFlags = WinShortcut.flags(for: scroll.winModifiers, layout: layout)
        let pickerFlags = WinShortcut.flags(for: picker.winModifiers, layout: layout)
        let recordingFlags = WinShortcut.flags(for: recording.winModifiers, layout: layout)

        var ctx = KeyContext(
            appKind: .normal,
            clipboardEnabled: false,
            captureEnabled: true,
            recordingEnabled: true,
            recordingShortcut: recording,
            scrollCaptureEnabled: true,
            scrollCaptureShortcut: scroll,
            colorPickerShortcut: picker
        )

        #expect(mapper.action(keyCode: KeyCode.l, flags: scrollFlags, context: ctx) == .command(.capture(.scroll)))
        #expect(mapper.action(keyCode: KeyCode.k, flags: pickerFlags, context: ctx) == .command(.capture(.colorPicker)))
        #expect(mapper.action(keyCode: KeyCode.r, flags: recordingFlags, context: ctx) == .command(.startRecording))

        // 功能开关关闭时各自回退为 .pass。
        ctx.scrollCaptureEnabled = false
        #expect(mapper.action(keyCode: KeyCode.l, flags: scrollFlags, context: ctx) == .pass)
        #expect(mapper.action(keyCode: KeyCode.k, flags: pickerFlags, context: ctx) == .command(.capture(.colorPicker)))
        ctx.scrollCaptureEnabled = true

        ctx.captureEnabled = false
        #expect(mapper.action(keyCode: KeyCode.l, flags: scrollFlags, context: ctx) == .pass)
        #expect(mapper.action(keyCode: KeyCode.k, flags: pickerFlags, context: ctx) == .pass)
        #expect(mapper.action(keyCode: KeyCode.r, flags: recordingFlags, context: ctx) == .command(.startRecording))
        ctx.captureEnabled = true

        ctx.recordingEnabled = false
        #expect(mapper.action(keyCode: KeyCode.r, flags: recordingFlags, context: ctx) == .pass)
        ctx.recordingEnabled = true

        // 排除应用（远程桌面等）全部放行。
        ctx.appKind = .excluded
        #expect(mapper.action(keyCode: KeyCode.l, flags: scrollFlags, context: ctx) == .pass)
        #expect(mapper.action(keyCode: KeyCode.k, flags: pickerFlags, context: ctx) == .pass)
        #expect(mapper.action(keyCode: KeyCode.r, flags: recordingFlags, context: ctx) == .pass)
        ctx.appKind = .normal

        // 裸字母快捷键与系统截图保留键均不拦截；功能键允许作为录屏全局热键。
        ctx.recordingShortcut = WinShortcut(keyCode: KeyCode.r, modifiers: [])
        #expect(mapper.action(keyCode: KeyCode.r, flags: [], context: ctx) == .pass)
        ctx.recordingShortcut = WinShortcut(keyCode: KeyCode.f9, modifiers: [])
        #expect(mapper.action(keyCode: KeyCode.f9, flags: [], context: ctx) == .command(.startRecording))

        ctx.colorPickerShortcut = WinShortcut(keyCode: KeyCode.k, modifiers: [])
        #expect(mapper.action(keyCode: KeyCode.k, flags: [], context: ctx) == .pass)

        let reservedSystem = WinShortcut(keyCode: KeyCode.four, modifiers: WinShortcut.modifiers(of: [.maskCommand, .maskShift], layout: layout))
        ctx.scrollCaptureShortcut = reservedSystem
        #expect(mapper.action(keyCode: KeyCode.four, flags: [.maskCommand, .maskShift], context: ctx) == .pass)
    }
}
