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
}
