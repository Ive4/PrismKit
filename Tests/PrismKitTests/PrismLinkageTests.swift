// SPDX-License-Identifier: MIT

import CoreGraphics
import CryptoKit
import Foundation
import JavaScriptCore
import Testing
@testable import PrismKit

@Suite("棱镜联动功能测试")
struct PrismLinkageTests {
    private func makeSolidCGImage(
        width: Int,
        height: Int,
        red: CGFloat,
        green: CGFloat,
        blue: CGFloat
    ) throws -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw NSError(domain: "PrismLinkageTests", code: 1)
        }
        ctx.setFillColor(red: red, green: green, blue: blue, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = ctx.makeImage() else {
            throw NSError(domain: "PrismLinkageTests", code: 2)
        }
        return image
    }

    // MARK: - 1. 截图翻译排版聚合与覆盖渲染

    @Test func captureTranslationMergeLinesAndOverlayRender() throws {
        #expect(CaptureTranslationLayout.mergeLines([]).isEmpty)

        // Vision 归一化坐标（左下为原点）：上方一行 maxY = 0.80，紧邻下一行 y = 0.69..0.74
        let englishBlocks = [
            RecognizedTextBlock(text: "Hello", rect: [0.10, 0.75, 0.25, 0.05]),
            RecognizedTextBlock(text: "world", rect: [0.10, 0.69, 0.22, 0.05]),
            RecognizedTextBlock(text: "Separate footer", rect: [0.10, 0.10, 0.35, 0.05]),
        ]
        let mergedEn = CaptureTranslationLayout.mergeLines(englishBlocks)
        #expect(mergedEn.count == 2)
        #expect(mergedEn[0].text == "Hello world")
        #expect(mergedEn[1].text == "Separate footer")

        let cjkBlocks = [
            RecognizedTextBlock(text: "中文第一行", rect: [0.10, 0.75, 0.30, 0.05]),
            RecognizedTextBlock(text: "第二行正文", rect: [0.10, 0.69, 0.30, 0.05]),
        ]
        let mergedCJK = CaptureTranslationLayout.mergeLines(cjkBlocks)
        #expect(mergedCJK.count == 1)
        #expect(mergedCJK[0].text == "中文第一行第二行正文")

        let lightBg = try makeSolidCGImage(width: 320, height: 200, red: 0.96, green: 0.96, blue: 0.97)
        let darkBg = try makeSolidCGImage(width: 320, height: 200, red: 0.08, green: 0.09, blue: 0.11)
        let blocks = [
            TranslatedTextBlock(
                sourceText: "Hello world",
                translatedText: "你好世界",
                normalizedRect: CGRect(x: 0.10, y: 0.50, width: 0.45, height: 0.16)
            )
        ]

        let overlayLight = try #require(CaptureTranslationRenderer.renderOverlay(baseImage: lightBg, blocks: blocks))
        #expect(overlayLight.width == 320)
        #expect(overlayLight.height == 200)

        let overlayDark = try #require(CaptureTranslationRenderer.renderOverlay(baseImage: darkBg, blocks: blocks))
        #expect(overlayDark.width == 320)
        #expect(overlayDark.height == 200)
    }

    // MARK: - 2. 本地一键抠图边界安全

    @Test func cutoutHandlesBlankSolidImageSafely() throws {
        let solid = try makeSolidCGImage(width: 16, height: 16, red: 1, green: 1, blue: 1)
        if let result = CaptureCutout.removeBackgroundInProcess(from: solid) {
            #expect(result.width > 0)
            #expect(result.height > 0)
        }
    }

    // MARK: - 3. 外接屏媒体键解码与 DDC 输入源解析

    @Test func ddcInputSourceReplyAndMediaKeyDecoder() {
        var reply: [UInt8] = [0x6E, 0x88, 0x02, 0x00, DisplayVCPCode.inputSource.rawValue, 0x00, 0x00, 0x00, 0x00, UInt8(DisplayInputSource.usbC.rawValue)]
        let checksum = reply.reduce(UInt8(0x50), ^)
        reply.append(checksum)

        #expect(DisplayDDC.parseReadReply(reply, expectedVCP: DisplayVCPCode.inputSource.rawValue, allowZeroMax: false) == nil)
        let parsed = DisplayDDC.parseReadReply(reply, expectedVCP: DisplayVCPCode.inputSource.rawValue, allowZeroMax: true)
        #expect(parsed == DDCValue(current: Int(DisplayInputSource.usbC.rawValue), max: 0))

        var corrupted = reply
        corrupted[10] ^= 0xFF
        #expect(DisplayDDC.parseReadReply(corrupted, expectedVCP: DisplayVCPCode.inputSource.rawValue, allowZeroMax: true) == nil)
        #expect(DisplayDDC.parseReadReply(reply, expectedVCP: DisplayVCPCode.brightness.rawValue, allowZeroMax: true) == nil)

        func makeMediaData1(keyCode: Int, keyState: Int) -> Int {
            (keyCode << 16) | (keyState << 8)
        }

        #expect(
            MediaKeyDecoder.decode(subtype: 8, data1: makeMediaData1(keyCode: MediaKeyDecoder.brightnessUp, keyState: 0x0A), flags: [])
            == .brightness(delta: MediaKeyDecoder.normalStep)
        )
        #expect(
            MediaKeyDecoder.decode(
                subtype: 8,
                data1: makeMediaData1(keyCode: MediaKeyDecoder.brightnessDown, keyState: 0x0A),
                flags: [.maskAlternate, .maskShift]
            ) == .brightness(delta: -MediaKeyDecoder.fineStep)
        )
        #expect(
            MediaKeyDecoder.decode(subtype: 8, data1: makeMediaData1(keyCode: MediaKeyDecoder.soundUp, keyState: 0x0A), flags: [])
            == .volume(delta: MediaKeyDecoder.normalStep)
        )
        #expect(
            MediaKeyDecoder.decode(subtype: 8, data1: makeMediaData1(keyCode: MediaKeyDecoder.soundDown, keyState: 0x0A), flags: [])
            == .volume(delta: -MediaKeyDecoder.normalStep)
        )
        #expect(
            MediaKeyDecoder.decode(subtype: 8, data1: makeMediaData1(keyCode: MediaKeyDecoder.mute, keyState: 0x0A), flags: [])
            == .muteToggle
        )
        // 按键松开或非 subtype 8 均应忽略
        #expect(MediaKeyDecoder.decode(subtype: 8, data1: makeMediaData1(keyCode: MediaKeyDecoder.brightnessUp, keyState: 0x0B), flags: []) == nil)
        #expect(MediaKeyDecoder.decode(subtype: 7, data1: makeMediaData1(keyCode: MediaKeyDecoder.brightnessUp, keyState: 0x0A), flags: []) == nil)
    }

    @Test func keyMapperSupportsNewGlobalShortcuts() {
        var cfg = KeyboardConfig()
        cfg.layout = .mac
        let mapper = KeyMapper(config: cfg)

        let capTransShortcut = WinShortcut(keyCode: KeyCode.f, modifiers: [.ctrl, .shift])
        let presentShortcut = WinShortcut(keyCode: KeyCode.s, modifiers: [.ctrl, .shift])
        let ctx = KeyContext(
            appKind: .normal,
            clipboardEnabled: true,
            togglePresentationModeShortcut: presentShortcut,
            translationEnabled: true,
            translationCaptureShortcut: capTransShortcut
        )

        #expect(
            mapper.action(keyCode: KeyCode.f, flags: [.maskControl, .maskShift], context: ctx)
            == .command(.capture(.translate))
        )
        #expect(
            mapper.action(keyCode: KeyCode.s, flags: [.maskControl, .maskShift], context: ctx)
            == .command(.togglePresentationMode)
        )
    }

    @Test func keyMapperRespectsFeatureEnabledFlags() {
        var cfg = KeyboardConfig()
        cfg.layout = .mac
        cfg.captureShortcut = WinShortcut(keyCode: KeyCode.a, modifiers: [.ctrl, .shift])
        let mapper = KeyMapper(config: cfg)

        let presentShortcut = WinShortcut(keyCode: KeyCode.s, modifiers: [.ctrl, .shift])
        let pinsShortcut = WinShortcut(keyCode: KeyCode.f, modifiers: [.ctrl, .shift])

        let enabledCtx = KeyContext(
            appKind: .normal,
            clipboardEnabled: true,
            togglePresentationModeShortcut: presentShortcut,
            togglePinsShortcut: pinsShortcut,
            translationEnabled: true,
            captureEnabled: true,
            screenPinsEnabled: true,
            presentationModeEnabled: true
        )
        #expect(mapper.action(keyCode: KeyCode.a, flags: [.maskControl, .maskShift], context: enabledCtx) != .pass)
        #expect(
            mapper.action(keyCode: KeyCode.s, flags: [.maskControl, .maskShift], context: enabledCtx)
            == .command(.togglePresentationMode)
        )
        #expect(
            mapper.action(keyCode: KeyCode.f, flags: [.maskControl, .maskShift], context: enabledCtx)
            == .command(.toggleAllPins)
        )

        let disabledCtx = KeyContext(
            appKind: .normal,
            clipboardEnabled: true,
            togglePresentationModeShortcut: presentShortcut,
            togglePinsShortcut: pinsShortcut,
            translationEnabled: true,
            captureEnabled: false,
            screenPinsEnabled: false,
            presentationModeEnabled: false
        )
        #expect(mapper.action(keyCode: KeyCode.a, flags: [.maskControl, .maskShift], context: disabledCtx) == .pass)
        #expect(mapper.action(keyCode: KeyCode.s, flags: [.maskControl, .maskShift], context: disabledCtx) == .pass)
        #expect(mapper.action(keyCode: KeyCode.f, flags: [.maskControl, .maskShift], context: disabledCtx) == .pass)
    }

    // MARK: - 4. 全局快捷短语校验、匹配缓冲与持久化

    @Test @MainActor func snippetTriggerValidationBufferAndStorePersistence() throws {
        #expect(SnippetTriggerValidator.validate("a", existing: []) == .failure(.tooShort))
        #expect(SnippetTriggerValidator.validate(String(repeating: "x", count: 33), existing: []) == .failure(.tooLong))
        #expect(SnippetTriggerValidator.validate(";my mail", existing: []) == .failure(.containsWhitespace))
        #expect(SnippetTriggerValidator.validate(";a\nb", existing: []) == .failure(.containsWhitespace))
        #expect(SnippetTriggerValidator.validate(";mail", existing: [";mail"]) == .failure(.duplicate))
        #expect(SnippetTriggerValidator.validate("  ;mail  ", existing: []) == .success(";mail"))

        let shortID = UUID()
        let longID = UUID()
        let snapshot = SnippetTriggerSnapshot(enabled: true, entries: [
            SnippetTriggerEntry(itemID: shortID, trigger: "mail", text: "short"),
            SnippetTriggerEntry(itemID: longID, trigger: ";mail", text: "user@example.com"),
        ])
        // 更长触发词应排在前面，避免被短触发词抢先截胡
        #expect(snapshot.entries.map(\.trigger) == [";mail", "mail"])

        var buffer = SnippetTriggerBuffer()
        #expect(buffer.append(";maix", snapshot: snapshot) == nil)
        buffer.backspace()
        let matched = buffer.append("l", snapshot: snapshot)
        #expect(matched?.itemID == longID)
        // 触发后缓冲自动清空，紧接输入不会立刻二次误触
        #expect(buffer.append(" ", snapshot: snapshot) == nil)

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismLinkageSnippet-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ClipboardStore(directory: dir)
        var triggerEvents: [[SnippetTriggerEntry]] = []
        store.onSnippetTriggersChanged = { triggerEvents.append($0) }

        let cap1 = ClipboardCapture(
            kind: .text,
            text: "user@example.com",
            extras: [:],
            fingerprint: ClipboardStore.fingerprint([Data("t".utf8), Data("user@example.com".utf8)]),
            sourceApp: nil
        )
        let cap2 = ClipboardCapture(
            kind: .text,
            text: "second@example.com",
            extras: [:],
            fingerprint: ClipboardStore.fingerprint([Data("t".utf8), Data("second@example.com".utf8)]),
            sourceApp: nil
        )
        store.add(cap1, maxItems: 20)
        store.add(cap2, maxItems: 20)

        let item1 = try #require(store.items.first { $0.text == "user@example.com" })
        let item2 = try #require(store.items.first { $0.text == "second@example.com" })

        #expect(store.setSnippetTrigger(";mail", for: item1.id) == .success(";mail"))
        #expect(store.snippetTriggerEntries.map(\.trigger) == [";mail"])
        #expect(!triggerEvents.isEmpty)

        // 另一条不能绑定重复触发词
        #expect(store.setSnippetTrigger(";mail", for: item2.id) == .failure(.duplicate))

        // 重载后仍能从磁盘读回触发词
        store.saveNow()
        let reloaded = ClipboardStore(directory: dir)
        #expect(reloaded.snippetTriggerEntries.map(\.trigger) == [";mail"])

        // 传空白可清除触发词
        #expect(reloaded.setSnippetTrigger("   ", for: item1.id) == .success(nil))
        #expect(reloaded.snippetTriggerEntries.isEmpty)
    }

    // MARK: - 5. 局域网手机互传（ChaCha20-Poly1305 互通、PIN 认证与本机确认闭环）

    @Test func phoneShareCryptoRFC8439AndSwiftJSInterop() throws {
        let context = try #require(JSContext())
        var jsException: String?
        context.exceptionHandler = { _, exc in
            jsException = exc?.toString()
        }
        context.evaluateScript(PhoneShareCrypto.inlineJS)
        context.evaluateScript("""
        function testDeriveKey(qrArr, pin, token) {
          return Array.prototype.slice.call(psDeriveKey(new Uint8Array(qrArr), pin, token));
        }
        function testAuthProof(keyArr, challenge, token) {
          return psAuthProof(new Uint8Array(keyArr), challenge, token);
        }
        function testSeal(keyArr, nonceArr, plainArr, aadArr) {
          return Array.prototype.slice.call(
            psAeadSeal(new Uint8Array(keyArr), new Uint8Array(nonceArr), new Uint8Array(plainArr), new Uint8Array(aadArr))
          );
        }
        function testOpen(keyArr, combinedArr, aadArr) {
          return Array.prototype.slice.call(
            psAeadOpen(new Uint8Array(keyArr), new Uint8Array(combinedArr), new Uint8Array(aadArr))
          );
        }
        """)
        #expect(jsException == nil)

        // 1. 密钥派生与 challenge HMAC 校验（Swift <-> JS 字节完全一致）
        let qrKey = Data((0..<32).map { UInt8(($0 * 7 + 3) & 0xFF) })
        let token = "tok_rfc8439_check"
        let pin = "123 456"
        let challenge = "00112233445566778899aabbccddeeff"

        let swiftKey = PhoneShareCrypto.deriveSessionKey(qrKey: qrKey, pin: pin, token: token)
        let swiftKeyBytes = swiftKey.withUnsafeBytes { Array($0) }
        let jsKeyVal = context.objectForKeyedSubscript("testDeriveKey").call(withArguments: [
            qrKey.map(Int.init),
            pin,
            token,
        ])
        #expect(jsException == nil)
        let jsKeyBytes = try #require(jsKeyVal?.toArray() as? [Int]).map(UInt8.init)
        #expect(jsKeyBytes == swiftKeyBytes)

        let swiftProof = PhoneShareCrypto.authProof(sessionKey: swiftKey, challenge: challenge, token: token)
        let jsProof = context.objectForKeyedSubscript("testAuthProof").call(withArguments: [
            swiftKeyBytes.map(Int.init),
            challenge,
            token,
        ])?.toString()
        #expect(jsException == nil)
        #expect(jsProof == swiftProof)

        // 2. ChaCha20-Poly1305 AEAD 与 Apple CryptoKit 逐字节互通（含空数据、中文 Emoji、跨 64B 多块）
        let cases: [(Data, Data, String)] = [
            (Data(), Data(repeating: 0x07, count: 12), "ps1|empty|aad"),
            (Data("你好 PrismKit 🔒🚀 ChaCha20-Poly1305!".utf8), Data((100..<112).map(UInt8.init)), "ps1|up-text|tok|sid"),
            (Data((0..<260).map { UInt8($0 & 0xFF) }), Data((200..<212).map(UInt8.init)), "ps1|up-chunk|tok|sid|u|1|1"),
        ]
        for (plain, nonce, aad) in cases {
            let swiftCombined = try PhoneShareCrypto.seal(plain, key: swiftKey, aad: aad, nonce: nonce)
            let jsCombinedVal = context.objectForKeyedSubscript("testSeal").call(withArguments: [
                swiftKeyBytes.map(Int.init),
                nonce.map(Int.init),
                plain.map(Int.init),
                Data(aad.utf8).map(Int.init),
            ])
            #expect(jsException == nil)
            let jsCombined = Data(try #require(jsCombinedVal?.toArray() as? [Int]).map(UInt8.init))
            // 逐字节对齐 CryptoKit 输出（等同 RFC 8439 §2.8）
            #expect(jsCombined == swiftCombined)

            // JS 解密 Swift 密文
            let jsOpenedVal = context.objectForKeyedSubscript("testOpen").call(withArguments: [
                swiftKeyBytes.map(Int.init),
                swiftCombined.map(Int.init),
                Data(aad.utf8).map(Int.init),
            ])
            #expect(jsException == nil)
            let jsOpened = Data(try #require(jsOpenedVal?.toArray() as? [Int]).map(UInt8.init))
            #expect(jsOpened == plain)

            // Swift 解密 JS 密文
            let swiftOpened = try PhoneShareCrypto.open(jsCombined, key: swiftKey, aad: aad)
            #expect(swiftOpened == plain)

            // 篡改密文/tag 或 AAD，双方均必须拒绝
            var tampered = [UInt8](swiftCombined)
            tampered[tampered.count - 1] ^= 0x01
            #expect(throws: (any Error).self) {
                _ = try PhoneShareCrypto.open(Data(tampered), key: swiftKey, aad: aad)
            }
            jsException = nil
            _ = context.objectForKeyedSubscript("testOpen").call(withArguments: [
                swiftKeyBytes.map(Int.init),
                tampered.map(Int.init),
                Data(aad.utf8).map(Int.init),
            ])
            #expect(jsException != nil)
            jsException = nil
        }
    }

    @Test func phoneShareSanitizationAndHTTPServerLoopback() async throws {
        let headerRaw = "POST /tok/upload-file/chunk?x=1 HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 5\r\nX-Filename: report.txt\r\nExpect: 100-continue\r\n\r\n"
        let parsed = try #require(ClipboardPhoneShare.parseHTTPHeaders(Data(headerRaw.utf8)))
        #expect(parsed.method == "POST")
        #expect(parsed.path == "/tok/upload-file/chunk")
        #expect(parsed.contentLength == 5)
        #expect(parsed.expectContinue)
        #expect(parsed.headers["x-filename"] == "report.txt")

        #expect(ClipboardPhoneShare.normalizePeerIP("::ffff:127.0.0.1") == "127.0.0.1")
        #expect(ClipboardPhoneShare.normalizePeerIP("fe80::1%en0") == "fe80::1")
        #expect(ClipboardPhoneShare.normalizePeerIP("::ffff:192.168.1.5%en0") == "192.168.1.5")

        #expect(ClipboardPhoneShare.sanitizeUploadFilename("../../etc/passwd") == "passwd")
        #expect(ClipboardPhoneShare.sanitizeUploadFilename("folder\\photo.png") == "photo.png")
        #expect(ClipboardPhoneShare.sanitizeUploadFilename("..") == "upload.bin")

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismLinkagePhoneShare-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        try Data("a".utf8).write(to: tempDir.appendingPathComponent("note.txt"))
        try Data("b".utf8).write(to: tempDir.appendingPathComponent("note (1).txt"))
        let unique = ClipboardPhoneShare.uniqueDownloadURL(in: tempDir, filename: "note.txt")
        #expect(unique.lastPathComponent == "note (2).txt")

        let secretText = "机密内容 Mac->Phone 🔐"
        let fixedQRKey = PhoneShareCrypto.makeQRKey()
        let fixedPIN = "654321"
        let server = PhoneShareHTTPServer(
            payload: .text(secretText),
            token: "testtok123",
            qrKey: fixedQRKey,
            pin: fixedPIN,
            requireMacApproval: true,
            downloadsDirectory: tempDir
        )
        let receivedTexts = Locked<[String]>([])
        let receivedFiles = Locked<[(URL, String, Int64, Bool)]>([])
        let approvals = Locked<[PhoneShareApprovalRequest]>([])
        server.onApprovalRequested = { req in
            approvals.update { $0.append(req) }
        }
        server.onReceivedText = { text in
            receivedTexts.update { $0.append(text) }
        }
        server.onReceivedFile = { url, name, bytes, copyFlag in
            receivedFiles.update { $0.append((url, name, bytes, copyFlag)) }
        }

        let port: UInt16 = try await withCheckedThrowingContinuation { cont in
            server.start { result in
                cont.resume(with: result)
            }
        }
        defer { server.stop() }

        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }

        // 1. HTML 外壳零明文泄漏，且无效 token 拒绝
        let homeURL = URL(string: "http://127.0.0.1:\(port)/testtok123")!
        let (homeData, homeResp) = try await session.data(from: homeURL)
        #expect((homeResp as? HTTPURLResponse)?.statusCode == 200)
        let html = try #require(String(data: homeData, encoding: .utf8))
        #expect(html.contains("ChaCha20-Poly1305"))
        #expect(!html.contains(secretText))
        #expect(!html.contains(fixedPIN))
        #expect(!html.contains(server.qrKeyFragment))

        let badURL = URL(string: "http://127.0.0.1:\(port)/wrongtok")!
        let (_, badResp) = try await session.data(from: badURL)
        #expect((badResp as? HTTPURLResponse)?.statusCode == 404)

        // 2. 未鉴权访问数据接口或旧版无加密路由一律拒绝
        let unauthMetaURL = URL(string: "http://127.0.0.1:\(port)/testtok123/meta")!
        let (_, unauthMetaResp) = try await session.data(from: unauthMetaURL)
        #expect((unauthMetaResp as? HTTPURLResponse)?.statusCode == 403)

        let (_, legacyDownloadResp) = try await session.data(from: URL(string: "http://127.0.0.1:\(port)/testtok123/download")!)
        #expect((legacyDownloadResp as? HTTPURLResponse)?.statusCode == 404)

        // 3. 错误 PIN 校验被拒并返回剩余次数
        var chalReq1 = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/testtok123/challenge")!)
        chalReq1.httpMethod = "POST"
        let (chalData1, chalResp1) = try await session.data(for: chalReq1)
        #expect((chalResp1 as? HTTPURLResponse)?.statusCode == 200)
        let ch1 = try #require((try JSONSerialization.jsonObject(with: chalData1) as? [String: Any])?["challenge"] as? String)

        let wrongKey = PhoneShareCrypto.deriveSessionKey(qrKey: fixedQRKey, pin: "000000", token: "testtok123")
        var badAuthReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/testtok123/auth")!)
        badAuthReq.httpMethod = "POST"
        badAuthReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        badAuthReq.httpBody = try JSONSerialization.data(withJSONObject: [
            "challenge": ch1,
            "proof": PhoneShareCrypto.authProof(sessionKey: wrongKey, challenge: ch1, token: "testtok123"),
        ])
        let (badAuthData, badAuthResp) = try await session.data(for: badAuthReq)
        #expect((badAuthResp as? HTTPURLResponse)?.statusCode == 403)
        let badAuthObj = try #require(try JSONSerialization.jsonObject(with: badAuthData) as? [String: Any])
        #expect((badAuthObj["remaining"] as? Int) == PhoneShareCrypto.maxFailedPinAttempts - 1)

        // 4. 正确 PIN 质询后进入待 Mac 确认状态，批准前仍禁止读取数据
        var chalReq2 = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/testtok123/challenge")!)
        chalReq2.httpMethod = "POST"
        let (chalData2, _) = try await session.data(for: chalReq2)
        let ch2 = try #require((try JSONSerialization.jsonObject(with: chalData2) as? [String: Any])?["challenge"] as? String)

        let validKey = PhoneShareCrypto.deriveSessionKey(qrKey: fixedQRKey, pin: fixedPIN, token: "testtok123")
        var goodAuthReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/testtok123/auth")!)
        goodAuthReq.httpMethod = "POST"
        goodAuthReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        goodAuthReq.httpBody = try JSONSerialization.data(withJSONObject: [
            "challenge": ch2,
            "proof": PhoneShareCrypto.authProof(sessionKey: validKey, challenge: ch2, token: "testtok123"),
            "device": "iPhone Test",
        ])
        let (goodAuthData, goodAuthResp) = try await session.data(for: goodAuthReq)
        #expect((goodAuthResp as? HTTPURLResponse)?.statusCode == 202)
        let goodAuthObj = try #require(try JSONSerialization.jsonObject(with: goodAuthData) as? [String: Any])
        #expect((goodAuthObj["status"] as? String) == "pending")
        let sid = try #require(goodAuthObj["sessionId"] as? String)

        for _ in 0..<40 where approvals.get().isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(approvals.get().first?.id == sid)
        #expect(approvals.get().first?.deviceName == "iPhone Test")

        // 未点击「允许连接」前仍 403
        var pendingMetaReq = URLRequest(url: unauthMetaURL)
        pendingMetaReq.setValue(sid, forHTTPHeaderField: "X-Session")
        let (_, pendingMetaResp) = try await session.data(for: pendingMetaReq)
        #expect((pendingMetaResp as? HTTPURLResponse)?.statusCode == 403)

        // 5. Mac 批准连接 -> 解密 /meta 和 /chunk/0 获取来自 Mac 的文本
        server.approveSession(sid)
        var statusReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/testtok123/auth-status")!)
        statusReq.setValue(sid, forHTTPHeaderField: "X-Session")
        var approvedReady = false
        for _ in 0..<40 {
            let (stData, stResp) = try await session.data(for: statusReq)
            if (stResp as? HTTPURLResponse)?.statusCode == 200,
               let stObj = try? JSONSerialization.jsonObject(with: stData) as? [String: Any],
               (stObj["status"] as? String) == "approved" {
                approvedReady = true
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(approvedReady)

        let (sealedMeta, metaResp) = try await session.data(for: pendingMetaReq)
        #expect((metaResp as? HTTPURLResponse)?.statusCode == 200)
        let plainMeta = try PhoneShareCrypto.open(
            sealedMeta,
            key: validKey,
            aad: PhoneShareCrypto.aadMeta(token: "testtok123", sessionID: sid)
        )
        let metaObj = try #require(try JSONSerialization.jsonObject(with: plainMeta) as? [String: Any])
        #expect((metaObj["kind"] as? String) == "text")
        #expect((metaObj["chunkCount"] as? Int) == 1)

        var chunkReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/testtok123/chunk/0")!)
        chunkReq.setValue(sid, forHTTPHeaderField: "X-Session")
        let (sealedChunk, chunkResp) = try await session.data(for: chunkReq)
        #expect((chunkResp as? HTTPURLResponse)?.statusCode == 200)
        let plainChunk = try PhoneShareCrypto.open(
            sealedChunk,
            key: validKey,
            aad: PhoneShareCrypto.aadDownloadChunk(token: "testtok123", sessionID: sid, index: 0, isFinal: true)
        )
        #expect(String(data: plainChunk, encoding: .utf8) == secretText)

        // 6. 加密发送文字到 Mac 剪贴板
        var textReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/testtok123/upload-text")!)
        textReq.httpMethod = "POST"
        textReq.setValue(sid, forHTTPHeaderField: "X-Session")
        textReq.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        textReq.httpBody = try PhoneShareCrypto.seal(
            Data("你好端到端加密".utf8),
            key: validKey,
            aad: PhoneShareCrypto.aadUploadText(token: "testtok123", sessionID: sid)
        )
        let (_, textResp) = try await session.data(for: textReq)
        #expect((textResp as? HTTPURLResponse)?.statusCode == 200)
        for _ in 0..<40 where receivedTexts.get().isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(receivedTexts.get() == ["你好端到端加密"])

        // 7. 多分片加密上传文件到临时下载目录
        let fullPayload = Data((0..<3072).map { UInt8(($0 * 13 + 5) & 0xFF) })
        let initMeta = try JSONSerialization.data(withJSONObject: [
            "filename": "秘密 报告.bin",
            "size": fullPayload.count,
            "copyClipboard": false,
        ])
        var initReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/testtok123/upload-file/init")!)
        initReq.httpMethod = "POST"
        initReq.setValue(sid, forHTTPHeaderField: "X-Session")
        initReq.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        initReq.httpBody = try PhoneShareCrypto.seal(
            initMeta,
            key: validKey,
            aad: PhoneShareCrypto.aadUploadInit(token: "testtok123", sessionID: sid)
        )
        let (initRespData, initResp) = try await session.data(for: initReq)
        #expect((initResp as? HTTPURLResponse)?.statusCode == 200)
        let uploadID = try #require((try JSONSerialization.jsonObject(with: initRespData) as? [String: Any])?["uploadId"] as? String)

        let part0 = fullPayload.prefix(2000)
        let part1 = fullPayload.dropFirst(2000)
        for (idx, slice, isFinal) in [(0, Data(part0), false), (1, Data(part1), true)] {
            var upChunkReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/testtok123/upload-file/chunk")!)
            upChunkReq.httpMethod = "POST"
            upChunkReq.setValue(sid, forHTTPHeaderField: "X-Session")
            upChunkReq.setValue(uploadID, forHTTPHeaderField: "X-Upload-Id")
            upChunkReq.setValue("\(idx)", forHTTPHeaderField: "X-Chunk-Index")
            upChunkReq.setValue(isFinal ? "1" : "0", forHTTPHeaderField: "X-Chunk-Final")
            upChunkReq.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            upChunkReq.httpBody = try PhoneShareCrypto.seal(
                slice,
                key: validKey,
                aad: PhoneShareCrypto.aadUploadChunk(token: "testtok123", sessionID: sid, uploadID: uploadID, index: idx, isFinal: isFinal)
            )
            let (_, upChunkResp) = try await session.data(for: upChunkReq)
            #expect((upChunkResp as? HTTPURLResponse)?.statusCode == 200)
        }
        for _ in 0..<40 where receivedFiles.get().isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        let files = receivedFiles.get()
        #expect(files.count == 1)
        let saved = try #require(files.first)
        #expect(saved.1 == "秘密 报告.bin")
        #expect(saved.2 == Int64(fullPayload.count))
        #expect(saved.3 == false)
        #expect(try Data(contentsOf: saved.0) == fullPayload)

        // 8. Mac 断开会话后立刻拒绝继续读取
        server.revokeSession(sid)
        var revoked = false
        for _ in 0..<40 {
            let (_, revokedResp) = try await session.data(for: pendingMetaReq)
            if (revokedResp as? HTTPURLResponse)?.statusCode == 403 {
                revoked = true
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(revoked)

        // 9. 验证连续输错 5 次安全码自动锁定
        let lockServer = PhoneShareHTTPServer(
            payload: .receiveOnly,
            token: "locktok",
            qrKey: fixedQRKey,
            pin: "123456",
            requireMacApproval: false,
            downloadsDirectory: tempDir
        )
        let pinLockedFlag = Locked(false)
        lockServer.onPinLocked = { pinLockedFlag.set(true) }
        let lockPort: UInt16 = try await withCheckedThrowingContinuation { cont in
            lockServer.start { cont.resume(with: $0) }
        }
        defer { lockServer.stop() }

        let badLockKey = PhoneShareCrypto.deriveSessionKey(qrKey: fixedQRKey, pin: "999999", token: "locktok")
        for attempt in 1...PhoneShareCrypto.maxFailedPinAttempts {
            var cReq = URLRequest(url: URL(string: "http://127.0.0.1:\(lockPort)/locktok/challenge")!)
            cReq.httpMethod = "POST"
            let (cData, cResp) = try await session.data(for: cReq)
            #expect((cResp as? HTTPURLResponse)?.statusCode == 200)
            let cVal = try #require((try JSONSerialization.jsonObject(with: cData) as? [String: Any])?["challenge"] as? String)

            var aReq = URLRequest(url: URL(string: "http://127.0.0.1:\(lockPort)/locktok/auth")!)
            aReq.httpMethod = "POST"
            aReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            aReq.httpBody = try JSONSerialization.data(withJSONObject: [
                "challenge": cVal,
                "proof": PhoneShareCrypto.authProof(sessionKey: badLockKey, challenge: cVal, token: "locktok"),
            ])
            let (_, aResp) = try await session.data(for: aReq)
            let expectedCode = attempt == PhoneShareCrypto.maxFailedPinAttempts ? 429 : 403
            #expect((aResp as? HTTPURLResponse)?.statusCode == expectedCode)
        }
        var postLockChal = URLRequest(url: URL(string: "http://127.0.0.1:\(lockPort)/locktok/challenge")!)
        postLockChal.httpMethod = "POST"
        let (_, postLockResp) = try await session.data(for: postLockChal)
        #expect((postLockResp as? HTTPURLResponse)?.statusCode == 429)
        for _ in 0..<40 where !pinLockedFlag.get() {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(pinLockedFlag.get())
    }

    @Test func phoneShareDirectScanAndMultiItemBidirectionalSync() async throws {
        // 1. JS <-> Swift interop with empty PIN (default scan-to-connect mode)
        let context = try #require(JSContext())
        var jsException: String?
        context.exceptionHandler = { _, exc in
            jsException = exc?.toString()
        }
        context.evaluateScript(PhoneShareCrypto.inlineJS)
        context.evaluateScript("""
        function testDeriveKeyEmptyPin(qrArr, token) {
          return Array.prototype.slice.call(psDeriveKey(new Uint8Array(qrArr), '', token));
        }
        """)
        let qrKey = PhoneShareCrypto.makeQRKey()
        let token = "direct_tok_01"
        let swiftKey = PhoneShareCrypto.deriveSessionKey(qrKey: qrKey, pin: "", token: token)
        let swiftKeyBytes = swiftKey.withUnsafeBytes { Array($0) }
        let jsKeyVal = context.objectForKeyedSubscript("testDeriveKeyEmptyPin").call(withArguments: [
            qrKey.map(Int.init),
            token,
        ])
        #expect(jsException == nil)
        let jsKeyBytes = try #require(jsKeyVal?.toArray() as? [Int]).map(UInt8.init)
        #expect(jsKeyBytes == swiftKeyBytes)

        // 2. Direct connect server (pin = "", requireMacApproval = false)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismLinkageDirectShare-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let server = PhoneShareHTTPServer(
            payload: .receiveOnly,
            token: token,
            qrKey: qrKey,
            pin: "",
            requireMacApproval: false,
            downloadsDirectory: tempDir
        )
        #expect(!server.requiresPIN)
        let outgoingUpdates = Locked<[[PhoneShareOutgoingItem]]>([])
        server.onOutgoingItemsChanged = { list in
            outgoingUpdates.update { $0.append(list) }
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { cont in
            server.start { cont.resume(with: $0) }
        }
        defer { server.stop() }

        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }

        // Challenge reports requirePin = false
        var chReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/\(token)/challenge")!)
        chReq.httpMethod = "POST"
        let (chData, chResp) = try await session.data(for: chReq)
        #expect((chResp as? HTTPURLResponse)?.statusCode == 200)
        let chObj = try #require(try JSONSerialization.jsonObject(with: chData) as? [String: Any])
        #expect((chObj["requirePin"] as? Bool) == false)
        let challenge = try #require(chObj["challenge"] as? String)

        // Auth immediately approves without PIN or Mac prompt
        var authReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/\(token)/auth")!)
        authReq.httpMethod = "POST"
        authReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        authReq.httpBody = try JSONSerialization.data(withJSONObject: [
            "challenge": challenge,
            "proof": PhoneShareCrypto.authProof(sessionKey: swiftKey, challenge: challenge, token: token),
            "device": "iPhone Direct",
        ])
        let (authData, authResp) = try await session.data(for: authReq)
        #expect((authResp as? HTTPURLResponse)?.statusCode == 200)
        let authObj = try #require(try JSONSerialization.jsonObject(with: authData) as? [String: Any])
        #expect((authObj["status"] as? String) == "approved")
        let sid = try #require(authObj["sessionId"] as? String)

        // Dynamically enqueue a text snippet and binary payload while connected
        let binaryPayload = Data((0..<512).map { UInt8($0 & 0xFF) })
        server.addPayload(.text("双向文本 123"))
        server.addPayload(.data(binaryPayload, filename: "demo.bin", mimeType: "application/octet-stream"))
        for _ in 0..<40 where (outgoingUpdates.get().last?.count ?? 0) < 2 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        // Fetch encrypted /items list
        var itemsReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/\(token)/items")!)
        itemsReq.setValue(sid, forHTTPHeaderField: "X-Session")
        let (sealedItems, itemsResp) = try await session.data(for: itemsReq)
        #expect((itemsResp as? HTTPURLResponse)?.statusCode == 200)
        let plainItems = try PhoneShareCrypto.open(
            sealedItems,
            key: swiftKey,
            aad: PhoneShareCrypto.aadItems(token: token, sessionID: sid)
        )
        let itemsObj = try #require(try JSONSerialization.jsonObject(with: plainItems) as? [String: Any])
        let items = try #require(itemsObj["items"] as? [[String: Any]])
        #expect(items.count == 2)
        #expect((items[0]["filename"] as? String) == "demo.bin")
        #expect((items[1]["inlineText"] as? String) == "双向文本 123")

        // Download encrypted item chunk by itemID
        let binID = try #require(items[0]["id"] as? String)
        var chunkReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/\(token)/item/\(binID)/chunk/0")!)
        chunkReq.setValue(sid, forHTTPHeaderField: "X-Session")
        let (sealedChunk, chunkResp) = try await session.data(for: chunkReq)
        #expect((chunkResp as? HTTPURLResponse)?.statusCode == 200)
        let plainChunk = try PhoneShareCrypto.open(
            sealedChunk,
            key: swiftKey,
            aad: PhoneShareCrypto.aadItemChunk(token: token, sessionID: sid, itemID: binID, index: 0, isFinal: true)
        )
        #expect(plainChunk == binaryPayload)

        // Remove one item and confirm revision/list update
        server.removeOutgoingItem(binID)
        for _ in 0..<40 where (outgoingUpdates.get().last?.count ?? 0) != 1 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let (sealedItemsAfter, _) = try await session.data(for: itemsReq)
        let plainAfter = try PhoneShareCrypto.open(
            sealedItemsAfter,
            key: swiftKey,
            aad: PhoneShareCrypto.aadItems(token: token, sessionID: sid)
        )
        let afterObj = try #require(try JSONSerialization.jsonObject(with: plainAfter) as? [String: Any])
        let afterItems = try #require(afterObj["items"] as? [[String: Any]])
        #expect(afterItems.count == 1)
        #expect((afterObj["revision"] as? Int ?? 0) > (itemsObj["revision"] as? Int ?? 0))
    }

    @Test func phoneShareQRAutoCollapseAndCollapsedLock() async throws {
        // Pure peer-blocking policy checks
        #expect(!ClipboardPhoneShare.shouldBlockNewPeerWhenCollapsed(
            qrCollapsed: false,
            hasApprovedSessions: true,
            isApprovedPeerIP: false
        ))
        #expect(!ClipboardPhoneShare.shouldBlockNewPeerWhenCollapsed(
            qrCollapsed: true,
            hasApprovedSessions: false,
            isApprovedPeerIP: false
        ))
        #expect(!ClipboardPhoneShare.shouldBlockNewPeerWhenCollapsed(
            qrCollapsed: true,
            hasApprovedSessions: true,
            isApprovedPeerIP: true
        ))
        #expect(ClipboardPhoneShare.shouldBlockNewPeerWhenCollapsed(
            qrCollapsed: true,
            hasApprovedSessions: true,
            isApprovedPeerIP: false
        ))

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismLinkageQRCollapse-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let qrKey = PhoneShareCrypto.makeQRKey()
        let token = "collapse_tok_01"
        let swiftKey = PhoneShareCrypto.deriveSessionKey(qrKey: qrKey, pin: "", token: token)
        let server = PhoneShareHTTPServer(
            payload: .receiveOnly,
            token: token,
            qrKey: qrKey,
            pin: "",
            requireMacApproval: false,
            downloadsDirectory: tempDir
        )
        let scannedCount = Locked(0)
        server.onQRScanned = {
            scannedCount.update { $0 += 1 }
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { cont in
            server.start { cont.resume(with: $0) }
        }
        defer { server.stop() }

        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }

        // HEAD request must NOT trigger onQRScanned
        var headReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/\(token)")!)
        headReq.httpMethod = "HEAD"
        let (_, headResp) = try await session.data(for: headReq)
        #expect((headResp as? HTTPURLResponse)?.statusCode == 200)
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(scannedCount.get() == 0)

        // GET request MUST trigger onQRScanned
        let (_, getResp) = try await session.data(from: URL(string: "http://127.0.0.1:\(port)/\(token)")!)
        #expect((getResp as? HTTPURLResponse)?.statusCode == 200)
        for _ in 0..<40 where scannedCount.get() == 0 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(scannedCount.get() == 1)

        // Authenticate initial client, collapse QR, then verify same-IP refresh still succeeds
        func authenticate() async throws -> Int {
            var chReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/\(token)/challenge")!)
            chReq.httpMethod = "POST"
            let (chData, _) = try await session.data(for: chReq)
            let challenge = try #require((try JSONSerialization.jsonObject(with: chData) as? [String: Any])?["challenge"] as? String)
            var authReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/\(token)/auth")!)
            authReq.httpMethod = "POST"
            authReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            authReq.httpBody = try JSONSerialization.data(withJSONObject: [
                "challenge": challenge,
                "proof": PhoneShareCrypto.authProof(sessionKey: swiftKey, challenge: challenge, token: token),
                "device": "iPhone Refresh",
            ])
            let (_, authResp) = try await session.data(for: authReq)
            return (authResp as? HTTPURLResponse)?.statusCode ?? 0
        }

        #expect(try await authenticate() == 200)
        server.setQRCollapsed(true)
        try await Task.sleep(nanoseconds: 30_000_000)
        #expect(try await authenticate() == 200)
        server.setQRCollapsed(false)
        try await Task.sleep(nanoseconds: 30_000_000)
        #expect(try await authenticate() == 200)
    }

    // MARK: - 6. 文件搜索可执行系统动作

    @Test func fileSearchQuickActionsCatalogAndSearch() throws {
        let catalogActions: [SystemQuickAction] = SystemFeature.catalog.compactMap {
            if case .action(let action) = $0.destination { return action }
            return nil
        }
        #expect(catalogActions.count == SystemQuickAction.allCases.count)
        #expect(Set(catalogActions) == Set(SystemQuickAction.allCases))

        let firstHits: [(String, SystemQuickAction)] = [
            ("切换深色模式", .toggleDarkMode),
            ("清空废纸篓", .emptyTrash),
            ("推出外接磁盘", .ejectExternalDrives),
            ("演示模式", .togglePresentationMode),
            ("手机互传", .openPhoneShare),
            ("滚动长截图", .startScrollCapture),
            ("屏幕取色", .startColorPicker),
            ("屏幕录制", .startRecording),
        ]
        for (query, action) in firstHits {
            let first = try #require(SystemFeature.search(query, browse: false).first)
            #expect(first.destination == .action(action))
            #expect(first.isAction == true)
            #expect(first.destination.url == nil)
        }

        let lockHit = try #require(SystemFeature.search("锁屏", browse: false).first { $0.destination == .action(.lockScreen) })
        #expect(lockHit.isAction == true)
        #expect(lockHit.destination.url == nil)
    }

    // MARK: - 7. 一键演示/会议模式快照恢复与配置持久化

    @Test @MainActor func presentationModeSnapshotAndConfigRoundTrip() throws {
        var keepAwakeMode: KeepAwakeDuration = .minutes30
        var pinsHidden = false
        var clipboardPaused = false
        var desktopIconsVisible = true
        var micMuted = false
        var micLockEnabled = false
        var lockedMicUID = ""
        var hudEvents: [(String, String)] = []

        var config = SystemEnhancementsConfig()
        config.presentationKeepAwake = true
        config.presentationHidePins = true
        config.presentationPauseClipboard = true
        config.presentationHideDesktopIcons = true
        config.presentationMicBehavior = .mute

        let hooks = PresentationModeManager.Hooks(
            currentKeepAwakeMode: { keepAwakeMode },
            setKeepAwakeMode: { keepAwakeMode = $0 },
            arePinsHidden: { pinsHidden },
            setPinsHidden: { newHidden in
                pinsHidden = newHidden
                return true
            },
            isClipboardPaused: { clipboardPaused },
            setClipboardPaused: { clipboardPaused = $0 },
            areDesktopIconsVisible: { desktopIconsVisible },
            setDesktopIconsVisible: { desktopIconsVisible = $0 },
            isMicMuted: { micMuted },
            setMicMuted: { newMuted in
                micMuted = newMuted
                return true
            },
            applyMicLock: { enabled, uid in
                micLockEnabled = enabled
                lockedMicUID = uid
            },
            showHUD: { symbol, title, _ in
                hudEvents.append((symbol, title))
            }
        )

        let manager = PresentationModeManager(hooks: hooks, configProvider: { config })
        #expect(!manager.isActive)
        #expect(manager.activate())
        #expect(manager.isActive)
        // 进入前已有 30 分钟亮屏计划，不应被覆写
        #expect(keepAwakeMode == .minutes30)
        #expect(pinsHidden == true)
        #expect(clipboardPaused == true)
        #expect(desktopIconsVisible == false)
        #expect(micMuted == true)
        #expect(hudEvents.count == 1)

        // 重复激活保持幂等，不重复弹 HUD
        #expect(manager.activate())
        #expect(hudEvents.count == 1)

        manager.deactivate()
        #expect(!manager.isActive)
        #expect(keepAwakeMode == .minutes30)
        #expect(pinsHidden == false)
        #expect(clipboardPaused == false)
        #expect(desktopIconsVisible == true)
        #expect(micMuted == false)
        #expect(hudEvents.count == 2)

        // 验证 forceLock + 程序退出时静默同步恢复
        keepAwakeMode = .off
        config.presentationMicBehavior = .forceLock
        #expect(manager.activate())
        #expect(keepAwakeMode == .indefinite)
        #expect(micLockEnabled == true)
        #expect(micMuted == true)
        #expect(lockedMicUID.isEmpty)

        manager.deactivateIfNeeded(synchronous: true)
        #expect(!manager.isActive)
        #expect(keepAwakeMode == .off)
        #expect(micLockEnabled == false)
        #expect(micMuted == false)
        // synchronous 退出不弹 exit HUD，仍是前 3 次（第 2 次 activate +1 -> 3）
        #expect(hudEvents.count == 3)

        // SystemEnhancementsConfig 编码/解码往返与旧版空 JSON 兼容
        var encodedCfg = SystemEnhancementsConfig()
        encodedCfg.presentationKeepAwake = false
        encodedCfg.presentationHideDesktopIcons = true
        encodedCfg.presentationMicBehavior = .forceLock
        encodedCfg.togglePresentationModeShortcut = WinShortcut(keyCode: KeyCode.p, modifiers: [.alt, .shift])
        let data = try JSONEncoder().encode(encodedCfg)
        let decodedCfg = try JSONDecoder().decode(SystemEnhancementsConfig.self, from: data)
        #expect(decodedCfg == encodedCfg)

        let legacyDecoded = try JSONDecoder().decode(SystemEnhancementsConfig.self, from: Data("{}".utf8))
        #expect(legacyDecoded.presentationModeEnabled == true)
        #expect(legacyDecoded.presentationKeepAwake == true)
        #expect(legacyDecoded.presentationHidePins == true)
        #expect(legacyDecoded.presentationPauseClipboard == true)
        #expect(legacyDecoded.presentationHideDesktopIcons == false)
        #expect(legacyDecoded.presentationMicBehavior == .keep)
    }

    @Test func featureToggleConfigRoundTripAndLegacyDefaults() throws {
        var capture = CaptureConfig()
        capture.enabled = false
        capture.detectUIElements = false
        capture.showKeyHints = false
        capture.defaultColorFormat = .hsl
        capture.keepCaptureHistory = false
        capture.enableScreenPins = false
        capture.enableScrollingCapture = false
        capture.enableAreaRecording = false
        capture.enableSmartRedaction = false
        capture.enableCutout = false
        capture.enableBarcodeScan = false
        capture.enableBeautifier = false
        capture.scrollCaptureShortcut = WinShortcut(keyCode: KeyCode.l, modifiers: [.ctrl, .alt])
        capture.colorPickerShortcut = WinShortcut(keyCode: KeyCode.k, modifiers: [.ctrl, .alt])
        let decodedCapture = try JSONDecoder().decode(CaptureConfig.self, from: JSONEncoder().encode(capture))
        #expect(decodedCapture == capture)
        let legacyCapture = try JSONDecoder().decode(CaptureConfig.self, from: Data("{}".utf8))
        #expect(legacyCapture.enabled == true)
        #expect(legacyCapture.detectUIElements == true)
        #expect(legacyCapture.showKeyHints == true)
        #expect(legacyCapture.defaultColorFormat == .hex)
        #expect(legacyCapture.keepCaptureHistory == true)
        #expect(legacyCapture.enableScreenPins == true)
        #expect(legacyCapture.enableScrollingCapture == true)
        #expect(legacyCapture.enableAreaRecording == true)
        #expect(legacyCapture.enableSmartRedaction == true)
        #expect(legacyCapture.enableCutout == true)
        #expect(legacyCapture.enableBarcodeScan == true)
        #expect(legacyCapture.enableBeautifier == true)
        #expect(legacyCapture.scrollCaptureShortcut == nil)
        #expect(legacyCapture.colorPickerShortcut == nil)

        var clipboard = ClipboardConfig()
        clipboard.phoneShareEnabled = false
        clipboard.hoverPreviewEnabled = false
        let decodedClipboard = try JSONDecoder().decode(ClipboardConfig.self, from: JSONEncoder().encode(clipboard))
        #expect(decodedClipboard == clipboard)
        let legacyClipboard = try JSONDecoder().decode(ClipboardConfig.self, from: Data("{}".utf8))
        #expect(legacyClipboard.phoneShareEnabled == true)
        #expect(legacyClipboard.hoverPreviewEnabled == true)

        var fileSearch = FileSearchConfig()
        fileSearch.searchSystemFeatures = false
        fileSearch.enableSystemQuickActions = false
        fileSearch.fileDialogJump = false
        let decodedFileSearch = try JSONDecoder().decode(FileSearchConfig.self, from: JSONEncoder().encode(fileSearch))
        #expect(decodedFileSearch == fileSearch)
        let legacyFileSearch = try JSONDecoder().decode(FileSearchConfig.self, from: Data("{}".utf8))
        #expect(legacyFileSearch.searchSystemFeatures == true)
        #expect(legacyFileSearch.enableSystemQuickActions == true)
        #expect(legacyFileSearch.fileDialogJump == true)

        var perf = PerformanceConfig()
        perf.showListeningPorts = false
        let decodedPerf = try JSONDecoder().decode(PerformanceConfig.self, from: JSONEncoder().encode(perf))
        #expect(decodedPerf == perf)
        let legacyPerf = try JSONDecoder().decode(PerformanceConfig.self, from: Data("{}".utf8))
        #expect(legacyPerf.showListeningPorts == true)
    }

    @Test func systemFeatureSearchRespectsDiscoveryAndActionFilters() {
        let settingsResults = SystemFeature.search("蓝牙", browse: false, includeSettingsAndUtilities: true, includeActions: false)
        let noSettingsResults = SystemFeature.search("蓝牙", browse: false, includeSettingsAndUtilities: false, includeActions: false)
        #expect(!settingsResults.isEmpty)
        #expect(noSettingsResults.isEmpty)

        let lockWithActions = SystemFeature.search("锁屏", browse: false, includeSettingsAndUtilities: false, includeActions: true)
        let lockWithoutActions = SystemFeature.search("锁屏", browse: false, includeSettingsAndUtilities: false, includeActions: false)
        #expect(!lockWithActions.isEmpty)
        #expect(lockWithoutActions.isEmpty)

        let shareDefault = SystemFeature.search("手机互传", browse: false, includeSettingsAndUtilities: true, includeActions: true)
        let shareBlocked = SystemFeature.search(
            "手机互传",
            browse: false,
            includeSettingsAndUtilities: true,
            includeActions: true,
            allowedAction: { $0 != .openPhoneShare }
        )
        #expect(shareBlocked.count < shareDefault.count)
    }
}
