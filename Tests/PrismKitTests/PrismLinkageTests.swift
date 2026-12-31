// SPDX-License-Identifier: MIT

import CoreGraphics
import CryptoKit
import Foundation
import JavaScriptCore
import Security
import Testing
@testable import PrismKit

private final class PinnedTLSURLSessionDelegate: NSObject, URLSessionDelegate {
    private let expectedCertificateDER: Data

    init(expectedCertificateDER: Data) {
        self.expectedCertificateDER = expectedCertificateDER
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let serverTrust = challenge.protectionSpace.serverTrust,
              let chain = SecTrustCopyCertificateChain(serverTrust) as? [SecCertificate],
              let leaf = chain.first else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        let leafDER = SecCertificateCopyData(leaf) as Data
        if leafDER == expectedCertificateDER {
            completionHandler(.useCredential, URLCredential(trust: serverTrust))
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}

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

    // MARK: - 5. 局域网手机互传（TLS 证书绑定、双向 HMAC 认证、6 位 SAS 核验码与原生流式互传）

    private func makePinnedSession(certificateDER: Data) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        let delegate = PinnedTLSURLSessionDelegate(expectedCertificateDER: certificateDER)
        return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }

    private func performChallenge(
        session: URLSession,
        port: UInt16,
        token: String,
        clientNonce: String
    ) async throws -> (HTTPURLResponse, [String: Any]) {
        var req = URLRequest(url: URL(string: "https://127.0.0.1:\(port)/\(token)/challenge")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["clientNonce": clientNonce])
        let (data, resp) = try await session.data(for: req)
        let httpResp = try #require(resp as? HTTPURLResponse)
        let obj = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        return (httpResp, obj)
    }

    @Test func phoneShareCryptoMutualAuthAndTLSIdentity() throws {
        let tlsID = try PhoneShareCrypto.makeTLSIdentity(lanIPs: ["192.168.1.50"])
        #expect(!tlsID.certificateDER.isEmpty)
        #expect(tlsID.fingerprintSHA256.count == 64)
        #expect(tlsID.shortFingerprint.count == 16)
        #expect(tlsID.formattedShortFingerprint.split(separator: "-").count == 4)
        #expect(SecCertificateCreateWithData(nil, tlsID.certificateDER as CFData) != nil)

        let context = try #require(JSContext())
        var jsException: String?
        context.exceptionHandler = { _, exc in
            jsException = exc?.toString()
        }
        context.evaluateScript(PhoneShareCrypto.inlineJS)
        context.evaluateScript("""
        function testDeriveKey(qrArr, pin, token, fp) {
          return Array.prototype.slice.call(psDeriveKey(new Uint8Array(qrArr), pin, token, fp));
        }
        function testClientProof(keyArr, challenge, clientNonce, token, fp) {
          return psClientAuthProof(new Uint8Array(keyArr), challenge, clientNonce, token, fp);
        }
        function testServerProof(keyArr, challenge, clientNonce, token, fp) {
          return psServerAuthProof(new Uint8Array(keyArr), challenge, clientNonce, token, fp);
        }
        function testPairingCode(keyArr, challenge, clientNonce, fp) {
          return psPairingCode(new Uint8Array(keyArr), challenge, clientNonce, fp);
        }
        """)
        #expect(jsException == nil)

        let qrKey = Data((0..<32).map { UInt8(($0 * 7 + 3) & 0xFF) })
        let token = "tok_tls_v2_check"
        let challenge = "00112233445566778899aabbccddeeff"
        let clientNonce = "ffeeddccbbaa99887766554433221100"
        let fp = tlsID.fingerprintSHA256

        for pin in ["123 456", ""] {
            let swiftKey = PhoneShareCrypto.deriveSessionKey(qrKey: qrKey, pin: pin, token: token, certFingerprint: fp)
            let swiftKeyBytes = swiftKey.withUnsafeBytes { Array($0) }
            let jsKeyVal = context.objectForKeyedSubscript("testDeriveKey").call(withArguments: [
                qrKey.map(Int.init), pin, token, fp,
            ])
            #expect(jsException == nil)
            let jsKeyBytes = try #require(jsKeyVal?.toArray() as? [Int]).map(UInt8.init)
            #expect(jsKeyBytes == swiftKeyBytes)

            let swiftC2S = PhoneShareCrypto.clientAuthProof(
                sessionKey: swiftKey, challenge: challenge, clientNonce: clientNonce, token: token, certFingerprint: fp
            )
            let jsC2S = context.objectForKeyedSubscript("testClientProof").call(withArguments: [
                swiftKeyBytes.map(Int.init), challenge, clientNonce, token, fp,
            ])?.toString()
            #expect(jsC2S == swiftC2S)

            let swiftS2C = PhoneShareCrypto.serverAuthProof(
                sessionKey: swiftKey, challenge: challenge, clientNonce: clientNonce, token: token, certFingerprint: fp
            )
            let jsS2C = context.objectForKeyedSubscript("testServerProof").call(withArguments: [
                swiftKeyBytes.map(Int.init), challenge, clientNonce, token, fp,
            ])?.toString()
            #expect(jsS2C == swiftS2C)
            #expect(swiftC2S != swiftS2C)

            let swiftCode = PhoneShareCrypto.pairingCode(
                sessionKey: swiftKey, challenge: challenge, clientNonce: clientNonce, certFingerprint: fp
            )
            let jsCode = context.objectForKeyedSubscript("testPairingCode").call(withArguments: [
                swiftKeyBytes.map(Int.init), challenge, clientNonce, fp,
            ])?.toString()
            #expect(swiftCode.count == 6)
            #expect(jsCode == swiftCode)

            // 篡改证书指纹或 clientNonce 必须改变派生密钥、证明与核验码
            let tamperedFP = String(fp.dropLast()) + (fp.last == "0" ? "1" : "0")
            let tamperedKey = PhoneShareCrypto.deriveSessionKey(qrKey: qrKey, pin: pin, token: token, certFingerprint: tamperedFP)
            #expect(tamperedKey.withUnsafeBytes { Array($0) } != swiftKeyBytes)
            let tamperedNonceProof = PhoneShareCrypto.clientAuthProof(
                sessionKey: swiftKey, challenge: challenge, clientNonce: "0123456789abcdef0123456789abcdef", token: token, certFingerprint: fp
            )
            #expect(tamperedNonceProof != swiftC2S)
            let tamperedNonceCode = PhoneShareCrypto.pairingCode(
                sessionKey: swiftKey, challenge: challenge, clientNonce: "0123456789abcdef0123456789abcdef", certFingerprint: fp
            )
            #expect(tamperedNonceCode != swiftCode)
        }
        #expect(PhoneShareCrypto.formatPairingCode("042918") == "042 918")
    }

    @Test func phoneShareSanitizationAndTLSServerLoopback() async throws {
        let headerRaw = "POST /tok/upload-file/chunk?x=1 HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 5\r\nCookie: foo=bar; ps_sid=abc123\r\nRange: bytes=0-9\r\nExpect: 100-continue\r\n\r\n"
        let parsed = try #require(ClipboardPhoneShare.parseHTTPHeaders(Data(headerRaw.utf8)))
        #expect(parsed.method == "POST")
        #expect(parsed.path == "/tok/upload-file/chunk")
        #expect(parsed.httpVersion == "HTTP/1.1")
        #expect(parsed.keepAlive)
        #expect(parsed.contentLength == 5)
        #expect(parsed.expectContinue)
        #expect(parsed.cookies["ps_sid"] == "abc123")
        #expect(parsed.cookies["foo"] == "bar")
        #expect(parsed.rangeHeader == "bytes=0-9")

        let closeRaw = "GET /tok HTTP/1.1\r\nConnection: close\r\n\r\n"
        let parsedClose = try #require(ClipboardPhoneShare.parseHTTPHeaders(Data(closeRaw.utf8)))
        #expect(!parsedClose.keepAlive)

        #expect(ClipboardPhoneShare.parseByteRange("bytes=0-5", totalLength: 10) == 0...5)
        #expect(ClipboardPhoneShare.parseByteRange("bytes=4-", totalLength: 10) == 4...9)
        #expect(ClipboardPhoneShare.parseByteRange("bytes=-3", totalLength: 10) == 7...9)
        #expect(ClipboardPhoneShare.parseByteRange("bytes=0-99", totalLength: 10) == 0...9)
        #expect(ClipboardPhoneShare.parseByteRange("bytes=10-12", totalLength: 10) == nil)
        #expect(ClipboardPhoneShare.parseByteRange("bytes=0-1,2-3", totalLength: 10) == nil)

        let disp = ClipboardPhoneShare.contentDisposition(inline: false, filename: "秘密 报告.txt")
        #expect(disp.hasPrefix("attachment; filename=\""))
        #expect(disp.contains("filename*=UTF-8''"))
        #expect(disp.contains("%E7%A7%98%E5%AF%86"))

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

        let secretText = "机密内容 Mac->Phone 🔐 0123456789"
        let secretData = Data(secretText.utf8)
        let fixedQRKey = PhoneShareCrypto.makeQRKey()
        let fixedPIN = "654321"
        let server = PhoneShareHTTPServer(
            payload: .data(secretData, filename: "秘密 报告.txt", mimeType: "text/plain; charset=utf-8"),
            token: "testtok123",
            qrKey: fixedQRKey,
            pin: fixedPIN,
            requireMacApproval: true,
            lanIPs: ["127.0.0.1"],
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

        let session = makePinnedSession(certificateDER: server.tlsCertificateDER)
        defer { session.finishTasksAndInvalidate() }

        // 1. HTTPS HTML 外壳零明文泄漏，且无效 token 或无票据下载拒绝
        let homeURL = URL(string: "https://127.0.0.1:\(port)/testtok123")!
        let (homeData, homeResp) = try await session.data(from: homeURL)
        #expect((homeResp as? HTTPURLResponse)?.statusCode == 200)
        let html = try #require(String(data: homeData, encoding: .utf8))
        #expect(html.contains("TLS"))
        #expect(!html.contains("psAeadOpen"))
        #expect(!html.contains(secretText))
        #expect(!html.contains(fixedPIN))
        #expect(!html.contains(server.qrKeyFragment))

        let (_, badResp) = try await session.data(from: URL(string: "https://127.0.0.1:\(port)/wrongtok")!)
        #expect((badResp as? HTTPURLResponse)?.statusCode == 404)

        let (_, noTicketResp) = try await session.data(from: URL(string: "https://127.0.0.1:\(port)/testtok123/download")!)
        #expect((noTicketResp as? HTTPURLResponse)?.statusCode == 404)

        let unauthItemsURL = URL(string: "https://127.0.0.1:\(port)/testtok123/items")!
        let (_, unauthItemsResp) = try await session.data(from: unauthItemsURL)
        #expect((unauthItemsResp as? HTTPURLResponse)?.statusCode == 403)

        var unauthTicketReq = URLRequest(url: URL(string: "https://127.0.0.1:\(port)/testtok123/item/abc/ticket")!)
        unauthTicketReq.httpMethod = "POST"
        let (_, unauthTicketResp) = try await session.data(for: unauthTicketReq)
        #expect((unauthTicketResp as? HTTPURLResponse)?.statusCode == 403)

        // 2. 错误 PIN 校验被拒并返回剩余次数
        let nonce1 = PhoneShareCrypto.makeClientNonce()
        let (chalResp1, chalObj1) = try await performChallenge(session: session, port: port, token: "testtok123", clientNonce: nonce1)
        #expect(chalResp1.statusCode == 200)
        let ch1 = try #require(chalObj1["challenge"] as? String)
        let certFP = try #require(chalObj1["certFingerprint"] as? String)
        #expect(certFP == server.certFingerprintSHA256)

        let wrongKey = PhoneShareCrypto.deriveSessionKey(qrKey: fixedQRKey, pin: "000000", token: "testtok123", certFingerprint: certFP)
        var badAuthReq = URLRequest(url: URL(string: "https://127.0.0.1:\(port)/testtok123/auth")!)
        badAuthReq.httpMethod = "POST"
        badAuthReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        badAuthReq.httpBody = try JSONSerialization.data(withJSONObject: [
            "challenge": ch1,
            "clientNonce": nonce1,
            "proof": PhoneShareCrypto.clientAuthProof(
                sessionKey: wrongKey, challenge: ch1, clientNonce: nonce1, token: "testtok123", certFingerprint: certFP
            ),
        ])
        let (badAuthData, badAuthResp) = try await session.data(for: badAuthReq)
        #expect((badAuthResp as? HTTPURLResponse)?.statusCode == 403)
        let badAuthObj = try #require(try JSONSerialization.jsonObject(with: badAuthData) as? [String: Any])
        #expect((badAuthObj["remaining"] as? Int) == PhoneShareCrypto.maxFailedAuthAttempts - 1)

        // 3. 正确双向认证：校验证书绑定 serverProof、SAS 核验码与安全 Cookie，批准前拒绝读取
        let nonce2 = PhoneShareCrypto.makeClientNonce()
        let (_, chalObj2) = try await performChallenge(session: session, port: port, token: "testtok123", clientNonce: nonce2)
        let ch2 = try #require(chalObj2["challenge"] as? String)

        let validKey = PhoneShareCrypto.deriveSessionKey(qrKey: fixedQRKey, pin: fixedPIN, token: "testtok123", certFingerprint: certFP)
        let expectedServerProof = PhoneShareCrypto.serverAuthProof(
            sessionKey: validKey, challenge: ch2, clientNonce: nonce2, token: "testtok123", certFingerprint: certFP
        )
        let expectedPairingCode = PhoneShareCrypto.pairingCode(
            sessionKey: validKey, challenge: ch2, clientNonce: nonce2, certFingerprint: certFP
        )
        var goodAuthReq = URLRequest(url: URL(string: "https://127.0.0.1:\(port)/testtok123/auth")!)
        goodAuthReq.httpMethod = "POST"
        goodAuthReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        goodAuthReq.httpBody = try JSONSerialization.data(withJSONObject: [
            "challenge": ch2,
            "clientNonce": nonce2,
            "proof": PhoneShareCrypto.clientAuthProof(
                sessionKey: validKey, challenge: ch2, clientNonce: nonce2, token: "testtok123", certFingerprint: certFP
            ),
            "device": "iPhone Test",
        ])
        let (goodAuthData, goodAuthResp) = try await session.data(for: goodAuthReq)
        let goodAuthHTTP = try #require(goodAuthResp as? HTTPURLResponse)
        #expect(goodAuthHTTP.statusCode == 202)
        let goodAuthObj = try #require(try JSONSerialization.jsonObject(with: goodAuthData) as? [String: Any])
        #expect((goodAuthObj["status"] as? String) == "pending")
        #expect((goodAuthObj["serverProof"] as? String) == expectedServerProof)
        let sid = try #require(goodAuthObj["sessionId"] as? String)
        let setCookie = try #require(goodAuthHTTP.value(forHTTPHeaderField: "Set-Cookie"))
        #expect(setCookie.contains("ps_sid=\(sid)"))
        #expect(setCookie.contains("Secure"))
        #expect(setCookie.contains("HttpOnly"))
        #expect(setCookie.contains("SameSite=Strict"))

        for _ in 0..<300 where approvals.get().isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(approvals.get().first?.id == sid)
        #expect(approvals.get().first?.deviceName == "iPhone Test")
        #expect(approvals.get().first?.pairingCode == expectedPairingCode)

        // 未批准前 403
        var pendingItemsReq = URLRequest(url: unauthItemsURL)
        pendingItemsReq.setValue(sid, forHTTPHeaderField: "X-Session")
        let (_, pendingItemsResp) = try await session.data(for: pendingItemsReq)
        #expect((pendingItemsResp as? HTTPURLResponse)?.statusCode == 403)

        // 4. Mac 批准连接 -> /items JSON -> /item/<id>/ticket -> /download/<ticket> 全量 + Range + UTF-8 文件名
        server.approveSession(sid)
        var statusReq = URLRequest(url: URL(string: "https://127.0.0.1:\(port)/testtok123/auth-status")!)
        statusReq.setValue(sid, forHTTPHeaderField: "X-Session")
        var approvedReady = false
        for _ in 0..<300 {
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

        // 伪造不匹配 Cookie 必须返回 403
        var forgedCookieReq = pendingItemsReq
        forgedCookieReq.setValue("ps_sid=forged_wrong_sid", forHTTPHeaderField: "Cookie")
        let (_, forgedResp) = try await session.data(for: forgedCookieReq)
        #expect((forgedResp as? HTTPURLResponse)?.statusCode == 403)

        let (itemsData, itemsResp) = try await session.data(for: pendingItemsReq)
        #expect((itemsResp as? HTTPURLResponse)?.statusCode == 200)
        let itemsObj = try #require(try JSONSerialization.jsonObject(with: itemsData) as? [String: Any])
        let items = try #require(itemsObj["items"] as? [[String: Any]])
        let itemID = try #require(items.first?["id"] as? String)

        var ticketReq = URLRequest(url: URL(string: "https://127.0.0.1:\(port)/testtok123/item/\(itemID)/ticket")!)
        ticketReq.httpMethod = "POST"
        ticketReq.setValue(sid, forHTTPHeaderField: "X-Session")
        let (ticketData, ticketResp) = try await session.data(for: ticketReq)
        #expect((ticketResp as? HTTPURLResponse)?.statusCode == 200)
        let ticketObj = try #require(try JSONSerialization.jsonObject(with: ticketData) as? [String: Any])
        let downloadPath = try #require(ticketObj["downloadUrl"] as? String)
        let downloadURL = URL(string: "https://127.0.0.1:\(port)\(downloadPath)")!

        // 无 Cookie 下载（模拟系统下载器交接）仍允许凭有效票据流式下载
        let (fullDownloadData, fullDownloadResp) = try await session.data(from: downloadURL)
        let fullHTTP = try #require(fullDownloadResp as? HTTPURLResponse)
        #expect(fullHTTP.statusCode == 200)
        #expect(fullDownloadData == secretData)
        let dlDisp = try #require(fullHTTP.value(forHTTPHeaderField: "Content-Disposition"))
        #expect(dlDisp.contains("filename*=UTF-8''"))
        #expect(dlDisp.contains("%E7%A7%98%E5%AF%86"))

        // Range 206 Partial Content
        var rangeReq = URLRequest(url: downloadURL)
        rangeReq.setValue("bytes=0-5", forHTTPHeaderField: "Range")
        let (rangeData, rangeResp) = try await session.data(for: rangeReq)
        let rangeHTTP = try #require(rangeResp as? HTTPURLResponse)
        #expect(rangeHTTP.statusCode == 206)
        #expect(rangeHTTP.value(forHTTPHeaderField: "Content-Range") == "bytes 0-5/\(secretData.count)")
        #expect(rangeData == secretData.prefix(6))

        // 伪造 Cookie 访问下载票据也必须 403
        var forgedDLReq = URLRequest(url: downloadURL)
        forgedDLReq.setValue("ps_sid=forged_wrong_sid", forHTTPHeaderField: "Cookie")
        let (_, forgedDLResp) = try await session.data(for: forgedDLReq)
        #expect((forgedDLResp as? HTTPURLResponse)?.statusCode == 403)

        // 5. 明文 TLS 上传文字到 Mac 剪贴板
        var textReq = URLRequest(url: URL(string: "https://127.0.0.1:\(port)/testtok123/upload-text")!)
        textReq.httpMethod = "POST"
        textReq.setValue(sid, forHTTPHeaderField: "X-Session")
        textReq.setValue("text/plain; charset=utf-8", forHTTPHeaderField: "Content-Type")
        textReq.httpBody = Data("你好 TLS 高速互传".utf8)
        let (_, textResp) = try await session.data(for: textReq)
        #expect((textResp as? HTTPURLResponse)?.statusCode == 200)
        for _ in 0..<300 where receivedTexts.get().isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(receivedTexts.get() == ["你好 TLS 高速互传"])

        // 6. 多分片跨 64KB 接收窗口原生流式上传文件
        let fullPayload = Data((0..<150_000).map { UInt8(($0 * 13 + 5) & 0xFF) })
        let initMeta = try JSONSerialization.data(withJSONObject: [
            "filename": "秘密 报告.bin",
            "size": fullPayload.count,
            "copyClipboard": false,
        ])
        var initReq = URLRequest(url: URL(string: "https://127.0.0.1:\(port)/testtok123/upload-file/init")!)
        initReq.httpMethod = "POST"
        initReq.setValue(sid, forHTTPHeaderField: "X-Session")
        initReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        initReq.httpBody = initMeta
        let (initRespData, initResp) = try await session.data(for: initReq)
        #expect((initResp as? HTTPURLResponse)?.statusCode == 200)
        let uploadID = try #require((try JSONSerialization.jsonObject(with: initRespData) as? [String: Any])?["uploadId"] as? String)

        let part0 = Data(fullPayload.prefix(90_000))
        let part1 = Data(fullPayload.dropFirst(90_000))
        for (idx, slice, isFinal) in [(0, part0, false), (1, part1, true)] {
            var upChunkReq = URLRequest(url: URL(string: "https://127.0.0.1:\(port)/testtok123/upload-file/chunk")!)
            upChunkReq.httpMethod = "POST"
            upChunkReq.setValue(sid, forHTTPHeaderField: "X-Session")
            upChunkReq.setValue(uploadID, forHTTPHeaderField: "X-Upload-Id")
            upChunkReq.setValue("\(idx)", forHTTPHeaderField: "X-Chunk-Index")
            upChunkReq.setValue(isFinal ? "1" : "0", forHTTPHeaderField: "X-Chunk-Final")
            upChunkReq.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            upChunkReq.httpBody = slice
            let (_, upChunkResp) = try await session.data(for: upChunkReq)
            #expect((upChunkResp as? HTTPURLResponse)?.statusCode == 200)
        }
        for _ in 0..<300 where receivedFiles.get().isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        let files = receivedFiles.get()
        #expect(files.count == 1)
        let saved = try #require(files.first)
        #expect(saved.1 == "秘密 报告.bin")
        #expect(saved.2 == Int64(fullPayload.count))
        #expect(saved.3 == false)
        #expect(try Data(contentsOf: saved.0) == fullPayload)

        // 7. Mac 断开会话后立刻拒绝继续读取 /items 与已签发下载票据
        server.revokeSession(sid)
        var revokedItems = false
        for _ in 0..<300 {
            let (_, revokedResp) = try await session.data(for: pendingItemsReq)
            if (revokedResp as? HTTPURLResponse)?.statusCode == 403 {
                revokedItems = true
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(revokedItems)
        let (_, revokedDLResp) = try await session.data(from: downloadURL)
        #expect((revokedDLResp as? HTTPURLResponse)?.statusCode == 403)

        // 8. 验证 PIN 与非 PIN 模式下连续输错 5 次均自动锁定
        for lockPin in ["123456", ""] {
            let tok = lockPin.isEmpty ? "locktok_nopin" : "locktok_pin"
            let lockServer = PhoneShareHTTPServer(
                payload: .receiveOnly,
                token: tok,
                qrKey: fixedQRKey,
                pin: lockPin,
                requireMacApproval: false,
                lanIPs: ["127.0.0.1"],
                downloadsDirectory: tempDir
            )
            let pinLockedFlag = Locked(false)
            lockServer.onPinLocked = { pinLockedFlag.set(true) }
            let lockPort: UInt16 = try await withCheckedThrowingContinuation { cont in
                lockServer.start { cont.resume(with: $0) }
            }
            defer { lockServer.stop() }
            let lockSession = makePinnedSession(certificateDER: lockServer.tlsCertificateDER)
            defer { lockSession.finishTasksAndInvalidate() }

            let badLockKey = PhoneShareCrypto.deriveSessionKey(
                qrKey: fixedQRKey,
                pin: lockPin.isEmpty ? "999999" : "999999",
                token: tok,
                certFingerprint: lockServer.certFingerprintSHA256
            )
            for attempt in 1...PhoneShareCrypto.maxFailedAuthAttempts {
                let cn = PhoneShareCrypto.makeClientNonce()
                let (cResp, cObj) = try await performChallenge(session: lockSession, port: lockPort, token: tok, clientNonce: cn)
                #expect(cResp.statusCode == 200)
                let cVal = try #require(cObj["challenge"] as? String)

                var aReq = URLRequest(url: URL(string: "https://127.0.0.1:\(lockPort)/\(tok)/auth")!)
                aReq.httpMethod = "POST"
                aReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
                aReq.httpBody = try JSONSerialization.data(withJSONObject: [
                    "challenge": cVal,
                    "clientNonce": cn,
                    "proof": PhoneShareCrypto.clientAuthProof(
                        sessionKey: badLockKey,
                        challenge: cVal,
                        clientNonce: cn,
                        token: tok,
                        certFingerprint: lockServer.certFingerprintSHA256
                    ),
                ])
                let (_, aResp) = try await lockSession.data(for: aReq)
                let expectedCode = attempt == PhoneShareCrypto.maxFailedAuthAttempts ? 429 : 403
                #expect((aResp as? HTTPURLResponse)?.statusCode == expectedCode)
            }
            let (postResp, _) = try await performChallenge(
                session: lockSession,
                port: lockPort,
                token: tok,
                clientNonce: PhoneShareCrypto.makeClientNonce()
            )
            #expect(postResp.statusCode == 429)
            for _ in 0..<300 where !pinLockedFlag.get() {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            #expect(pinLockedFlag.get())
        }
    }

    @Test func phoneShareLayoutMetricsAndFilter() {
        #expect(PhoneShareLayoutMetrics.defaultSize == NSSize(width: 760, height: 580))
        #expect(PhoneShareLayoutMetrics.minSize == NSSize(width: 640, height: 480))
        #expect(PhoneShareLayoutMetrics.defaultQRCollapsed)
        #expect(PhoneShareHTTPServer.pinRotationInterval == 30)

        #expect(PhoneTransferFilter.all.matches(isIncoming: true))
        #expect(PhoneTransferFilter.all.matches(isIncoming: false))
        #expect(PhoneTransferFilter.incoming.matches(isIncoming: true))
        #expect(!PhoneTransferFilter.incoming.matches(isIncoming: false))
        #expect(!PhoneTransferFilter.outgoing.matches(isIncoming: true))
        #expect(PhoneTransferFilter.outgoing.matches(isIncoming: false))
    }

    @Test func phoneSharePCShortURLAndRotatingPINGraceWindow() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismLinkagePCPin-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let server = PhoneShareHTTPServer(
            payload: .text("Hello PC"),
            token: "pctok01",
            qrKey: PhoneShareCrypto.makeQRKey(),
            pin: "112233",
            requireMacApproval: true,
            autoRotatePIN: true,
            lanIPs: ["127.0.0.1"],
            downloadsDirectory: tempDir
        )

        let port: UInt16 = try await withCheckedThrowingContinuation { cont in
            server.start { result in cont.resume(with: result) }
        }
        defer { server.stop() }

        let session = makePinnedSession(certificateDER: server.tlsCertificateDER)
        defer { session.finishTasksAndInvalidate() }

        // 1. PC 短地址根路径 GET / 返回响应式网页且不泄露安全码
        let (rootData, rootResp) = try await session.data(from: URL(string: "https://127.0.0.1:\(port)/")!)
        #expect((rootResp as? HTTPURLResponse)?.statusCode == 200)
        let rootHTML = try #require(String(data: rootData, encoding: .utf8))
        #expect(rootHTML.contains("TLS"))
        #expect(!rootHTML.contains("112233"))
        #expect(!rootHTML.contains(server.qrKeyFragment))

        // 2. 通过 mode: "pin" + zeroKey 使用初始安全码鉴权并批准
        let zeroKey = Data(repeating: 0, count: 32)
        let cn1 = PhoneShareCrypto.makeClientNonce()
        let (_, chObj1) = try await performChallenge(session: session, port: port, token: "pctok01", clientNonce: cn1)
        let ch1 = try #require(chObj1["challenge"] as? String)
        let fp = try #require(chObj1["certFingerprint"] as? String)
        let pinKey1 = PhoneShareCrypto.deriveSessionKey(qrKey: zeroKey, pin: "112233", token: "pctok01", certFingerprint: fp)
        var authReq1 = URLRequest(url: URL(string: "https://127.0.0.1:\(port)/pctok01/auth")!)
        authReq1.httpMethod = "POST"
        authReq1.setValue("application/json", forHTTPHeaderField: "Content-Type")
        authReq1.httpBody = try JSONSerialization.data(withJSONObject: [
            "mode": "pin",
            "challenge": ch1,
            "clientNonce": cn1,
            "proof": PhoneShareCrypto.clientAuthProof(sessionKey: pinKey1, challenge: ch1, clientNonce: cn1, token: "pctok01", certFingerprint: fp),
            "device": "Windows PC",
        ])
        let (authData1, authResp1) = try await session.data(for: authReq1)
        #expect((authResp1 as? HTTPURLResponse)?.statusCode == 202)
        let sid1 = try #require((try JSONSerialization.jsonObject(with: authData1) as? [String: Any])?["sessionId"] as? String)
        server.approveSession(sid1)

        // 3. 轮换安全码（保留短宽限窗）：已批准会话不受影响，宽限窗内旧码仍可用
        server.rotatePINNow(graceWindow: 5.0)
        let newPIN = server.activeAccessPIN
        #expect(newPIN != "112233")
        #expect(newPIN.count == 6)

        var itemsReq = URLRequest(url: URL(string: "https://127.0.0.1:\(port)/pctok01/items")!)
        itemsReq.setValue(sid1, forHTTPHeaderField: "X-Session")
        let (_, itemsResp) = try await session.data(for: itemsReq)
        #expect((itemsResp as? HTTPURLResponse)?.statusCode == 200)

        let cnGrace = PhoneShareCrypto.makeClientNonce()
        let (_, chObjGrace) = try await performChallenge(session: session, port: port, token: "pctok01", clientNonce: cnGrace)
        let chGrace = try #require(chObjGrace["challenge"] as? String)
        var graceReq = URLRequest(url: URL(string: "https://127.0.0.1:\(port)/pctok01/auth")!)
        graceReq.httpMethod = "POST"
        graceReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        graceReq.httpBody = try JSONSerialization.data(withJSONObject: [
            "mode": "pin",
            "challenge": chGrace,
            "clientNonce": cnGrace,
            "proof": PhoneShareCrypto.clientAuthProof(sessionKey: pinKey1, challenge: chGrace, clientNonce: cnGrace, token: "pctok01", certFingerprint: fp),
            "device": "Windows PC",
        ])
        let (_, graceResp) = try await session.data(for: graceReq)
        #expect((graceResp as? HTTPURLResponse)?.statusCode == 202)

        // 4. 宽限窗失效后再用旧码必须被拒绝，而当前新码通过
        server.rotatePINNow(graceWindow: -1)
        let expiredPIN = newPIN
        let activePIN = server.activeAccessPIN
        let cnExp = PhoneShareCrypto.makeClientNonce()
        let (_, chObjExp) = try await performChallenge(session: session, port: port, token: "pctok01", clientNonce: cnExp)
        let chExp = try #require(chObjExp["challenge"] as? String)
        let expiredKey = PhoneShareCrypto.deriveSessionKey(qrKey: zeroKey, pin: expiredPIN, token: "pctok01", certFingerprint: fp)
        var expReq = URLRequest(url: URL(string: "https://127.0.0.1:\(port)/pctok01/auth")!)
        expReq.httpMethod = "POST"
        expReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        expReq.httpBody = try JSONSerialization.data(withJSONObject: [
            "mode": "pin",
            "challenge": chExp,
            "clientNonce": cnExp,
            "proof": PhoneShareCrypto.clientAuthProof(sessionKey: expiredKey, challenge: chExp, clientNonce: cnExp, token: "pctok01", certFingerprint: fp),
            "device": "Windows PC",
        ])
        let (_, expResp) = try await session.data(for: expReq)
        #expect((expResp as? HTTPURLResponse)?.statusCode == 403)

        let cnNew = PhoneShareCrypto.makeClientNonce()
        let (_, chObjNew) = try await performChallenge(session: session, port: port, token: "pctok01", clientNonce: cnNew)
        let chNew = try #require(chObjNew["challenge"] as? String)
        let activeKey = PhoneShareCrypto.deriveSessionKey(qrKey: zeroKey, pin: activePIN, token: "pctok01", certFingerprint: fp)
        var newReq = URLRequest(url: URL(string: "https://127.0.0.1:\(port)/pctok01/auth")!)
        newReq.httpMethod = "POST"
        newReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        newReq.httpBody = try JSONSerialization.data(withJSONObject: [
            "mode": "pin",
            "challenge": chNew,
            "clientNonce": cnNew,
            "proof": PhoneShareCrypto.clientAuthProof(sessionKey: activeKey, challenge: chNew, clientNonce: cnNew, token: "pctok01", certFingerprint: fp),
            "device": "Windows PC",
        ])
        let (_, newResp) = try await session.data(for: newReq)
        #expect((newResp as? HTTPURLResponse)?.statusCode == 202)
    }

    @Test func phoneShareDirectScanAndMultiItemBidirectionalSync() async throws {
        let qrKey = PhoneShareCrypto.makeQRKey()
        let token = "direct_tok_01"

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
            lanIPs: ["127.0.0.1"],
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

        let session = makePinnedSession(certificateDER: server.tlsCertificateDER)
        defer { session.finishTasksAndInvalidate() }

        let cn = PhoneShareCrypto.makeClientNonce()
        let (chResp, chObj) = try await performChallenge(session: session, port: port, token: token, clientNonce: cn)
        #expect(chResp.statusCode == 200)
        #expect((chObj["requirePin"] as? Bool) == false)
        let challenge = try #require(chObj["challenge"] as? String)
        let certFP = try #require(chObj["certFingerprint"] as? String)

        let swiftKey = PhoneShareCrypto.deriveSessionKey(qrKey: qrKey, pin: "", token: token, certFingerprint: certFP)
        var authReq = URLRequest(url: URL(string: "https://127.0.0.1:\(port)/\(token)/auth")!)
        authReq.httpMethod = "POST"
        authReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        authReq.httpBody = try JSONSerialization.data(withJSONObject: [
            "challenge": challenge,
            "clientNonce": cn,
            "proof": PhoneShareCrypto.clientAuthProof(
                sessionKey: swiftKey, challenge: challenge, clientNonce: cn, token: token, certFingerprint: certFP
            ),
            "device": "iPhone Direct",
        ])
        let (authData, authResp) = try await session.data(for: authReq)
        #expect((authResp as? HTTPURLResponse)?.statusCode == 200)
        let authObj = try #require(try JSONSerialization.jsonObject(with: authData) as? [String: Any])
        #expect((authObj["status"] as? String) == "approved")
        let sid = try #require(authObj["sessionId"] as? String)

        // 动态添加文本和二进制文件
        let binaryPayload = Data((0..<512).map { UInt8($0 & 0xFF) })
        server.addPayload(.text("双向文本 123"))
        server.addPayload(.data(binaryPayload, filename: "demo.bin", mimeType: "application/octet-stream"))
        for _ in 0..<300 where (outgoingUpdates.get().last?.count ?? 0) < 2 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        // 获取 /items JSON 列表
        var itemsReq = URLRequest(url: URL(string: "https://127.0.0.1:\(port)/\(token)/items")!)
        itemsReq.setValue(sid, forHTTPHeaderField: "X-Session")
        let (itemsData, itemsResp) = try await session.data(for: itemsReq)
        #expect((itemsResp as? HTTPURLResponse)?.statusCode == 200)
        let itemsObj = try #require(try JSONSerialization.jsonObject(with: itemsData) as? [String: Any])
        let items = try #require(itemsObj["items"] as? [[String: Any]])
        #expect(items.count == 2)
        #expect((items[0]["filename"] as? String) == "demo.bin")
        #expect((items[1]["inlineText"] as? String) == "双向文本 123")

        // 申请票据并下载二进制与文本项（顺序多次复用 Keep-Alive 连接）
        let binID = try #require(items[0]["id"] as? String)
        var binTicketReq = URLRequest(url: URL(string: "https://127.0.0.1:\(port)/\(token)/item/\(binID)/ticket")!)
        binTicketReq.httpMethod = "POST"
        binTicketReq.setValue(sid, forHTTPHeaderField: "X-Session")
        let (binTicketData, binTicketResp) = try await session.data(for: binTicketReq)
        #expect((binTicketResp as? HTTPURLResponse)?.statusCode == 200)
        let binTicketObj = try #require(try JSONSerialization.jsonObject(with: binTicketData) as? [String: Any])
        let binDLURL = URL(string: "https://127.0.0.1:\(port)\(try #require(binTicketObj["downloadUrl"] as? String))")!
        let (binData, binResp) = try await session.data(from: binDLURL)
        #expect((binResp as? HTTPURLResponse)?.statusCode == 200)
        #expect(binData == binaryPayload)

        let textID = try #require(items[1]["id"] as? String)
        var textTicketReq = URLRequest(url: URL(string: "https://127.0.0.1:\(port)/\(token)/item/\(textID)/ticket")!)
        textTicketReq.httpMethod = "POST"
        textTicketReq.setValue(sid, forHTTPHeaderField: "X-Session")
        let (textTicketData, _) = try await session.data(for: textTicketReq)
        let textTicketObj = try #require(try JSONSerialization.jsonObject(with: textTicketData) as? [String: Any])
        let textPreviewURL = URL(string: "https://127.0.0.1:\(port)\(try #require(textTicketObj["previewUrl"] as? String))")!
        let (textData, textResp) = try await session.data(from: textPreviewURL)
        #expect((textResp as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(data: textData, encoding: .utf8) == "双向文本 123")

        // 移除条目后旧票据立即失效且 revision 递增
        server.removeOutgoingItem(binID)
        for _ in 0..<300 where (outgoingUpdates.get().last?.count ?? 0) != 1 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let (_, removedTicketResp) = try await session.data(from: binDLURL)
        #expect((removedTicketResp as? HTTPURLResponse)?.statusCode == 403 || (removedTicketResp as? HTTPURLResponse)?.statusCode == 404)

        let (itemsAfterData, _) = try await session.data(for: itemsReq)
        let afterObj = try #require(try JSONSerialization.jsonObject(with: itemsAfterData) as? [String: Any])
        let afterItems = try #require(afterObj["items"] as? [[String: Any]])
        #expect(afterItems.count == 1)
        #expect((afterObj["revision"] as? Int ?? 0) > (itemsObj["revision"] as? Int ?? 0))
    }

    @Test func phoneShareQRAutoCollapseAndCollapsedLock() async throws {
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
        let server = PhoneShareHTTPServer(
            payload: .receiveOnly,
            token: token,
            qrKey: qrKey,
            pin: "",
            requireMacApproval: false,
            lanIPs: ["127.0.0.1"],
            downloadsDirectory: tempDir
        )
        let swiftKey = PhoneShareCrypto.deriveSessionKey(
            qrKey: qrKey, pin: "", token: token, certFingerprint: server.certFingerprintSHA256
        )
        let scannedCount = Locked(0)
        server.onQRScanned = {
            scannedCount.update { $0 += 1 }
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { cont in
            server.start { cont.resume(with: $0) }
        }
        defer { server.stop() }

        let session = makePinnedSession(certificateDER: server.tlsCertificateDER)
        defer { session.finishTasksAndInvalidate() }

        var headReq = URLRequest(url: URL(string: "https://127.0.0.1:\(port)/\(token)")!)
        headReq.httpMethod = "HEAD"
        let (_, headResp) = try await session.data(for: headReq)
        #expect((headResp as? HTTPURLResponse)?.statusCode == 200)
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(scannedCount.get() == 0)

        let (_, getResp) = try await session.data(from: URL(string: "https://127.0.0.1:\(port)/\(token)")!)
        #expect((getResp as? HTTPURLResponse)?.statusCode == 200)
        for _ in 0..<300 where scannedCount.get() == 0 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(scannedCount.get() == 1)

        func authenticate() async throws -> Int {
            let cn = PhoneShareCrypto.makeClientNonce()
            let (_, chObj) = try await performChallenge(session: session, port: port, token: token, clientNonce: cn)
            let challenge = try #require(chObj["challenge"] as? String)
            let fp = try #require(chObj["certFingerprint"] as? String)
            var authReq = URLRequest(url: URL(string: "https://127.0.0.1:\(port)/\(token)/auth")!)
            authReq.httpMethod = "POST"
            authReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            authReq.httpBody = try JSONSerialization.data(withJSONObject: [
                "challenge": challenge,
                "clientNonce": cn,
                "proof": PhoneShareCrypto.clientAuthProof(
                    sessionKey: swiftKey, challenge: challenge, clientNonce: cn, token: token, certFingerprint: fp
                ),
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
