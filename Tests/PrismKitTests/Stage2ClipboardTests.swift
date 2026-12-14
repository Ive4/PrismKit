// SPDX-License-Identifier: MIT

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PrismKit

@Suite("Stage 2 剪贴板增强")
struct Stage2ClipboardTests {
    private func makeSolidPNGData(width: Int, height: Int) throws -> Data {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cg = try #require(ctx.makeImage())
        let out = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cg, nil)
        #expect(CGImageDestinationFinalize(dest))
        return out as Data
    }

    // MARK: - ClipboardTransforms

    @Test func mergePDFLineBreaksPreservesParagraphsAndHandlesHyphensAndCJK() {
        let englishPDF = """
        This is a long
        sentence with inter-
        national words.

        Second paragraph
        continues here.
        """
        let mergedEnglish = ClipboardTransforms.mergePDFLineBreaks(englishPDF)
        #expect(mergedEnglish == "This is a long sentence with international words.\n\nSecond paragraph continues here.")

        let chinesePDF = "这是第一行\n接着第二行内容。\r\n\r\n第二段开头\n继续第二段。"
        let mergedChinese = ClipboardTransforms.mergePDFLineBreaks(chinesePDF)
        #expect(mergedChinese == "这是第一行接着第二行内容。\n\n第二段开头继续第二段。")
    }

    @Test func jsonFormatAndMinifyAndValidation() throws {
        let raw = #"{"b":1,"a":[true,"x/y"]}"#
        #expect(ClipboardTransforms.isValidJSON(raw))
        #expect(!ClipboardTransforms.isValidJSON("plain text"))
        #expect(!ClipboardTransforms.isValidJSON("123"))

        let pretty = try #require(ClipboardTransforms.formatJSON(raw))
        #expect(pretty.contains("\n"))
        #expect(pretty.contains(#""x/y""#))

        let minified = try #require(ClipboardTransforms.minifyJSON(pretty))
        #expect(!minified.contains("\n"))
        #expect(minified == #"{"a":[true,"x/y"],"b":1}"#)
    }

    @Test func base64AndURLRoundTripAndValidation() throws {
        let sample = "Hello 拾穗 PrismKit! a=1&b=2 /path?q=测试"
        let b64 = ClipboardTransforms.base64Encode(sample)
        #expect(ClipboardTransforms.base64Decode(b64) == sample)
        #expect(ClipboardTransforms.base64Decode("not base64!!") == nil)
        #expect(ClipboardTransforms.base64Decode("test") == nil)

        let urlEncoded = ClipboardTransforms.urlEncode(sample)
        #expect(!urlEncoded.contains(" "))
        #expect(!urlEncoded.contains("&"))
        #expect(ClipboardTransforms.urlDecode(urlEncoded) == sample)
        #expect(ClipboardTransforms.urlDecode("bad%ZZ") == nil)
    }

    @Test func extractURLsAndEmailsAndTrimBlankLines() {
        let text = """
        Contact alice@example.com or bob.smith@corp.io and alice@example.com.
        Docs: https://example.com/docs?a=1 and http://localhost:8080/test, also https://example.com/docs?a=1.
        Ignore code file main.py and script.sh.
        """
        #expect(ClipboardTransforms.extractEmails(text) == ["alice@example.com", "bob.smith@corp.io"])
        #expect(ClipboardTransforms.extractURLs(text) == [
            "https://example.com/docs?a=1",
            "http://localhost:8080/test",
        ])

        let messy = "\n\n  \nfirst\n\n\nsecond\n   \nthird\n\n"
        #expect(ClipboardTransforms.trimBlankLines(messy) == "first\n\nsecond\n\nthird")
    }

    @Test func caseConversionsAndAvailableActions() {
        #expect(ClipboardTransforms.convertCase("hello world", style: .uppercase) == "HELLO WORLD")
        #expect(ClipboardTransforms.convertCase("Hello World", style: .lowercase) == "hello world")
        #expect(ClipboardTransforms.convertCase("hello world", style: .titleCase) == "Hello World")
        #expect(ClipboardTransforms.convertCase("user_profile_id", style: .camelCase) == "userProfileId")
        #expect(ClipboardTransforms.convertCase("XMLHttpRequest", style: .snakeCase) == "xml_http_request")
        #expect(ClipboardTransforms.convertCase("userProfileID", style: .snakeCase) == "user_profile_id")

        let jsonActions = ClipboardTransforms.availableActions(for: #"{"k":1}"#)
        #expect(jsonActions.contains(.formatJSON))
        #expect(jsonActions.contains(.base64Encode))
        #expect(!jsonActions.contains(.mergePDFLineBreaks))

        let multilineActions = ClipboardTransforms.availableActions(for: "line one\nline two\n\n\nline three")
        #expect(multilineActions.contains(.mergePDFLineBreaks))
        #expect(multilineActions.contains(.trimBlankLines))

        let encodedActions = ClipboardTransforms.availableActions(for: "SGVsbG8gV29ybGQ=")
        #expect(encodedActions.contains(.base64Decode))
        #expect(!encodedActions.contains(.urlDecode))

        let urlEncActions = ClipboardTransforms.availableActions(for: "hello%20world")
        #expect(urlEncActions.contains(.urlDecode))
    }

    @Test func imageCompressionAndDownscale1x() throws {
        let png = try makeSolidPNGData(width: 200, height: 100)
        let jpeg = try #require(ClipboardTransforms.compressedJPEGData(from: png, quality: 0.8, maxScale1x: 1.0))
        #expect(jpeg.count > 0)
        #expect(ClipboardImage.size(of: jpeg) == CGSize(width: 200, height: 100))

        let png1x = try #require(ClipboardTransforms.downscaledPNG1x(from: png, scale: 2.0))
        #expect(ClipboardImage.size(of: png1x) == CGSize(width: 100, height: 50))
    }

    // MARK: - ClipboardSnippetExpander

    @Test func snippetPlaceholderDetectionAndExpansion() {
        #expect(ClipboardSnippetExpander.containsPlaceholders("Today: {date}"))
        #expect(ClipboardSnippetExpander.containsPlaceholders("Fmt: {date:yyyy/MM/dd}"))
        #expect(ClipboardSnippetExpander.containsPlaceholders("ID: {uuid}"))
        #expect(ClipboardSnippetExpander.containsPlaceholders("Clip: {clipboard}"))
        #expect(!ClipboardSnippetExpander.containsPlaceholders(#"{"json": "value"}"#))
        #expect(!ClipboardSnippetExpander.containsPlaceholders("plain {unknown} text"))

        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = .current
        comps.year = 2026
        comps.month = 4
        comps.day = 15
        comps.hour = 9
        comps.minute = 5
        let fixedDate = comps.date!

        let template = "D={date}|C={date:yyyy/MM/dd}|T={time}|DT={datetime}|W={weekday}|U={uuid}|P={clipboard}|K={unknown}"
        // Critical: clipboard contains placeholders that MUST NOT be expanded recursively!
        let maliciousClipboard = "literal-{uuid}-{clipboard}-{date}"
        var uuidCount = 0
        let expanded = ClipboardSnippetExpander.expand(
            template,
            clipboard: maliciousClipboard,
            now: fixedDate,
            uuid: {
                uuidCount += 1
                return "UUID-\(uuidCount)"
            }
        )

        #expect(uuidCount == 1)
        #expect(expanded.contains("D=2026-04-15|"))
        #expect(expanded.contains("C=2026/04/15|"))
        #expect(expanded.contains("T=09:05|"))
        #expect(expanded.contains("DT=2026-04-15 09:05|"))
        #expect(!expanded.contains("{weekday}"))
        #expect(expanded.contains("|U=UUID-1|"))
        #expect(expanded.contains("|P=literal-{uuid}-{clipboard}-{date}|"))
        #expect(expanded.contains("|K={unknown}"))
    }

    // MARK: - ClipboardPhoneShare

    @Test func phoneShareGeneratesSharpQRCode() throws {
        #expect(ClipboardPhoneShare.generateQRCode(for: "") == nil)
        let image = try #require(ClipboardPhoneShare.generateQRCode(for: "https://example.com/prismkit", size: 220))
        #expect(image.size == NSSize(width: 220, height: 220))
        let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #expect(cg != nil)
        #expect((cg?.width ?? 0) >= 220)
    }

    // MARK: - ClipboardController Snippet Integration

    @Test @MainActor func controllerExpandsProtectedSnippetsWithoutSelfLoop() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismKitStage2Clip-\(UUID().uuidString)", isDirectory: true)
        let board = NSPasteboard.withUniqueName()
        let suiteName = "PrismKitStage2ClipTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let configStore = ConfigStore(defaults: defaults)
        defer {
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: dir)
        }

        let store = ClipboardStore(directory: dir)
        let template = "Wrap: {clipboard}"
        store.add(
            ClipboardCapture(
                kind: .text,
                text: template,
                fingerprint: ClipboardStore.fingerprint([Data("text".utf8), Data(template.utf8)])
            ),
            maxItems: 10
        )
        let item = try #require(store.items.first)
        store.togglePin(item.id)
        let pinnedItem = try #require(store.items.first)

        let controller = ClipboardController(configStore: configStore, store: store, pasteboard: board)

        // Normal paste with different system clipboard expands {clipboard}
        board.clearContents()
        board.setString("Hello", forType: .string)
        controller.paste(pinnedItem)
        #expect(board.string(forType: .string) == "Wrap: Hello")

        // Self-loop guard: if current system clipboard equals template itself, {clipboard} resolves to empty
        board.clearContents()
        board.setString(template, forType: .string)
        controller.paste(pinnedItem)
        #expect(board.string(forType: .string) == "Wrap: ")

        // Disabling snippet expansion pastes literal template
        configStore.config.clipboard.enableSnippetVariables = false
        board.clearContents()
        board.setString("Hello", forType: .string)
        controller.paste(pinnedItem)
        #expect(board.string(forType: .string) == template)
        store.saveNow()
    }

    @MainActor @Test func testPastePlainTextDirectlyAndStoreTransientCleanup() throws {
        let board = NSPasteboard.withUniqueName()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PrismKitStage2ClipCleanup-\(UUID().uuidString)")
        defer {
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: dir)
        }

        let attr = NSAttributedString(string: "Rich Formatted Text", attributes: [.font: NSFont.boldSystemFont(ofSize: 14)])
        let rtf = try attr.data(from: NSRange(location: 0, length: attr.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        board.clearContents()
        board.setData(rtf, forType: .rtf)
        board.setString("Rich Formatted Text", forType: .string)
        #expect(board.types?.contains(.rtf) == true)

        ClipboardController.pastePlainTextDirectly(pasteboard: board, sendPasteKey: false)
        #expect(board.string(forType: .string) == "Rich Formatted Text")
        #expect(board.types?.contains(.rtf) != true)

        let store = ClipboardStore(directory: dir)
        store.add(
            ClipboardCapture(
                kind: .text,
                text: "First entry",
                fingerprint: ClipboardStore.fingerprint([Data("text".utf8), Data("First entry".utf8)])
            ),
            maxItems: 10
        )
        store.add(
            ClipboardCapture(
                kind: .text,
                text: "Second entry",
                fingerprint: ClipboardStore.fingerprint([Data("text".utf8), Data("Second entry".utf8)])
            ),
            maxItems: 10
        )
        let victim = try #require(store.items.first)
        store.delete(victim.id)
        #expect(store.items.count == 1)
        #expect(store.canUndo)

        store.releaseTransientCaches()
        #expect(store.items.count == 1)
        store.clearUndoStack()
        #expect(!store.canUndo)
        #expect(store.items.count == 1)
    }
}
