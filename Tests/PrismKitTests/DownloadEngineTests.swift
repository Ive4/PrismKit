// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import PrismKit

private final class MockHeadURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let (response, data) = handler(request)
        if let loc = response.value(forHTTPHeaderField: "Location"),
           let target = URL(string: loc, relativeTo: request.url)?.absoluteURL,
           (300..<400).contains(response.statusCode) {
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            if !Updater.allowedRedirect(from: request.url, to: target) {
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocolDidFinishLoading(self)
            }
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("共享下载引擎与 aria2 底座", .serialized)
struct DownloadEngineTests {
    @Test func fiveLayerAria2DetectionPriorityAndVersionParsing() {
        let home = URL(fileURLWithPath: "/Users/tester")
        let appSupport = URL(fileURLWithPath: "/Users/tester/Library/Application Support")
        let custom = "/custom/aria2c"
        let managed = "/Users/tester/Library/Application Support/PrismKit/bin/aria2c"
        let localBin = "/Users/tester/.local/bin/aria2c"
        let brew = "/opt/homebrew/bin/aria2c"
        let sys = "/usr/bin/aria2c"

        let all = Set([custom, managed, localBin, brew, sys])
        let d1 = Aria2SidecarManager.detectBinary(
            customPath: custom,
            homeDirectory: home,
            appSupportBase: appSupport,
            environment: ["PATH": "/usr/bin"],
            isExecutable: { all.contains($0) },
            versionProbe: { _ in "1.37.0" }
        )
        #expect(d1?.source == .custom)
        #expect(d1?.path == custom)

        let noCustom = Set([managed, localBin, brew, sys])
        let d2 = Aria2SidecarManager.detectBinary(
            customPath: "",
            homeDirectory: home,
            appSupportBase: appSupport,
            environment: ["PATH": "/usr/bin"],
            isExecutable: { noCustom.contains($0) },
            versionProbe: { _ in "1.37.0" }
        )
        #expect(d2?.source == .managed)

        let localOnly = Set([localBin, brew, sys])
        #expect(Aria2SidecarManager.detectBinary(
            customPath: "",
            homeDirectory: home,
            appSupportBase: appSupport,
            environment: ["PATH": "/usr/bin"],
            isExecutable: { localOnly.contains($0) },
            versionProbe: { _ in "1.37.0" }
        )?.source == .localBin)

        let brewOnly = Set([brew, sys])
        #expect(Aria2SidecarManager.detectBinary(
            customPath: "",
            homeDirectory: home,
            appSupportBase: appSupport,
            environment: ["PATH": "/usr/bin"],
            isExecutable: { brewOnly.contains($0) },
            versionProbe: { _ in "1.37.0" }
        )?.source == .homebrew)

        let pathOnly = Set([sys])
        #expect(Aria2SidecarManager.detectBinary(
            customPath: "",
            homeDirectory: home,
            appSupportBase: appSupport,
            environment: ["PATH": "/usr/bin"],
            isExecutable: { pathOnly.contains($0) },
            versionProbe: { _ in "1.37.0" }
        )?.source == .systemPath)

        // Version parser: English & Chinese
        let en = "aria2 version 1.37.0\nEnabled Features: Async DNS, HTTPS, Message Digest\n"
        let pEn = Aria2SidecarManager.parseVersionOutput(en)
        #expect(pEn?.version == "1.37.0")
        #expect(Aria2SidecarManager.isSupportedVersion("1.37.0", hasHTTPS: true, hasMessageDigest: true))

        let zh = "aria2 版本 1.37.0\n已启用的功能: Async DNS, HTTPS, Message Digest\n"
        let pZh = Aria2SidecarManager.parseVersionOutput(zh)
        #expect(pZh?.version == "1.37.0")
        #expect(pZh?.hasHTTPS == true)
        #expect(pZh?.hasMessageDigest == true)

        #expect(!Aria2SidecarManager.isSupportedVersion("1.34.0", hasHTTPS: true, hasMessageDigest: true))
        #expect(!Aria2SidecarManager.isSupportedVersion("1.37.0", hasHTTPS: false, hasMessageDigest: true))
        #expect(!Aria2SidecarManager.isSupportedVersion("1.37.0", hasHTTPS: true, hasMessageDigest: false))
    }

    @Test func writesOwnerOnly0600ConfigWithoutSecretInArgs() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PrismKitAria2Test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let confURL = dir.appendingPathComponent("run/aria2.conf")
        let sessionURL = dir.appendingPathComponent("data/aria2.session")
        let secret = Aria2SidecarManager.generateSecretHex()
        #expect(secret.count == 64)

        let conf = Aria2SidecarManager.buildConfigContents(
            port: 16800,
            secret: secret,
            sessionFile: sessionURL,
            config: DownloadConfig(),
            httpProxy: "http://127.0.0.1:7890"
        )
        #expect(conf.contains("rpc-secret=\(secret)"))
        #expect(conf.contains("rpc-listen-all=false"))
        #expect(conf.contains("rpc-allow-origin-all=false"))
        #expect(conf.contains("file-allocation=none"))
        #expect(conf.contains("content-disposition-default-utf8=true"))
        #expect(conf.contains("no-proxy=127.0.0.1,localhost,::1"))

        try Aria2SidecarManager.writeOwnerOnlyFile(at: confURL, contents: Data(conf.utf8))
        let attrs = try FileManager.default.attributesOfItem(atPath: confURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        #expect((perms & 0o777) == 0o600)
    }

    @Test func proxyDetectorDistinguishesDirectHTTPAndSocks5Only() {
        var cfg = DownloadConfig()
        cfg.proxyMode = .systemHTTP
        #expect(DownloadProxyDetector.detect(config: cfg, systemSettings: [:], environment: [:]) == .direct)

        let httpSettings: [String: Any] = ["HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": 7890]
        #expect(DownloadProxyDetector.detect(config: cfg, systemSettings: httpSettings, environment: [:]) == .http("http://127.0.0.1:7890"))

        let socksSettings: [String: Any] = ["SOCKSEnable": 1, "SOCKSProxy": "127.0.0.1", "SOCKSPort": 1080]
        #expect(DownloadProxyDetector.detect(config: cfg, systemSettings: socksSettings, environment: [:]) == .socks5Only("socks5://127.0.0.1:1080"))

        cfg.proxyMode = .custom
        cfg.customProxyURL = "socks5://127.0.0.1:1081"
        #expect(DownloadProxyDetector.detect(config: cfg, systemSettings: [:], environment: [:]) == .socks5Only("socks5://127.0.0.1:1081"))
    }

    @Test func diskPreflightEnforces1_25xSafetyMargin() {
        let dir = FileManager.default.temporaryDirectory
        let ok = DownloadDiskPreflight.check(expectedBytes: 1000, destinationDirectory: dir, availableBytesOverride: 1250)
        #expect(ok.ok)
        #expect(ok.shortfallBytes == 0)

        let fail = DownloadDiskPreflight.check(expectedBytes: 1000, destinationDirectory: dir, availableBytesOverride: 1000)
        #expect(!fail.ok)
        #expect(fail.requiredBytes == 1250)
        #expect(fail.shortfallBytes == 250)
    }

    @Test func redactorMasksSecretsAndDetectsSignedURLs() {
        let raw = "Bearer 0123456789abcdef0123456789abcdef hf_secret12345 sk-proj99999999 https://u:pw123@cdn.example/a.gguf?token=tok123&sig=s999&X-Amz-Signature=deadbeef"
        let cleaned = DownloadRedactor.redact(raw)
        #expect(!cleaned.contains("0123456789abcdef"))
        #expect(!cleaned.contains("hf_secret12345"))
        #expect(!cleaned.contains("sk-proj99999999"))
        #expect(!cleaned.contains("pw123"))
        #expect(!cleaned.contains("tok123"))
        #expect(!cleaned.contains("s999"))
        #expect(!cleaned.contains("deadbeef"))

        let signedURL = URL(string: "https://cdn.example/a.gguf?X-Amz-Signature=deadbeef&token=abc")!
        #expect(DownloadRedactor.hasSignedQuery(signedURL))
        #expect(DownloadRedactor.sanitizeURLString(signedURL.absoluteString) == "https://cdn.example/a.gguf")

        let plainURL = URL(string: "https://hf-mirror.com/Qwen/model.gguf")!
        #expect(!DownloadRedactor.hasSignedQuery(plainURL))
    }

    @MainActor @Test func configBackCompatShortcutSlotBitfieldAndD1D2Policies() throws {
        // Backwards compatible AppConfig decode without downloads key
        let decoded = try JSONDecoder().decode(AppConfig.self, from: Data("{}".utf8))
        #expect(decoded.downloads.enabled == true)
        #expect(decoded.downloads.restartResumePolicy == .keepPaused)
        #expect(decoded.downloads.clipboardDetectionMode == .onNewDownloadSheet)
        #expect(decoded.downloads.enableMagnetBT == false)

        // Shortcut slot exclusion
        var cfg = AppConfig()
        let dlShortcut = WinShortcut(keyCode: KeyCode.d, modifiers: [.ctrl, .alt])
        cfg.downloads.openShortcut = dlShortcut
        #expect(!cfg.otherGlobalShortcuts(excluding: .openDownloadWorkbench).contains(dlShortcut))
        #expect(cfg.otherGlobalShortcuts(excluding: .openArchive).contains(dlShortcut))

        // Bitfield sampling
        let record = DownloadTaskRecord(
            taskID: UUID(),
            aria2GID: "abc",
            originKind: .userManual,
            taskKind: .genericFile,
            title: "file.bin",
            sourceLabel: "直链",
            sanitizedURL: "https://example.com/file.bin",
            destinationPath: "/tmp/file.bin",
            engineKind: .aria2,
            status: .active,
            statusText: nil,
            completedBytes: 50,
            totalBytes: 100,
            bytesPerSec: 10,
            etaSeconds: 5,
            connections: 8,
            bitfield: "f0",
            numPieces: 8,
            expectedSHA256: nil,
            verifiedSHA256: nil,
            resumable: true,
            errorCode: nil,
            errorMessage: nil,
            createdAt: Date(),
            updatedAt: Date(),
            childFileCount: 1,
            completedFileCount: 0
        )
        let segs = record.sampledSegments(bucketCount: 8)
        #expect(segs.count == 8)
        #expect(segs.prefix(4).allSatisfy { $0 == .completed })
        #expect(segs.suffix(4).allSatisfy { $0 == .empty })

        // D1 restart keep-paused reconciliation
        let reconciled = DownloadWorkbenchController.reconcileOnLoad([record], policy: .keepPaused)
        #expect(reconciled[0].status == .paused)
        #expect(reconciled[0].bytesPerSec == 0)

        // D2 clipboard gating
        #expect(DownloadWorkbenchController.extractClipboardHTTPURL(from: "https://example.com/a.zip", mode: .off) == nil)
        #expect(DownloadWorkbenchController.extractClipboardHTTPURL(from: "https://example.com/a.zip", mode: .onNewDownloadSheet) == "https://example.com/a.zip")
        #expect(DownloadWorkbenchController.extractClipboardHTTPURL(from: "not a url", mode: .onNewDownloadSheet) == nil)

        // Presentation mode notification muting
        #expect(DownloadCompletionNotifier.shouldDeliver(notifyEnabled: true, muteInPresentationMode: true, isPresentationModeActive: false))
        #expect(!DownloadCompletionNotifier.shouldDeliver(notifyEnabled: true, muteInPresentationMode: true, isPresentationModeActive: true))
    }

    @Test func updaterPreflightRejectsHTTPSDowngradeRedirectAndFallsBackCleanly() async throws {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockHeadURLProtocol.self]
        let mockSession = URLSession(configuration: cfg, delegate: UpdaterRedirectBlockDelegate(), delegateQueue: nil)

        // HTTPS -> HTTP downgrade MUST throw UpdateError.invalidResponse
        MockHeadURLProtocol.handler = { req in
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 302,
                httpVersion: "HTTP/1.1",
                headerFields: ["Location": "http://insecure.example/PrismKit.dmg"]
            )!
            return (resp, Data())
        }
        await #expect(throws: UpdateError.self) {
            try await Updater.preflightHeadRedirectCheck(
                url: URL(string: "https://github.com/Ive4/PrismKit/releases/download/v1/PrismKit.dmg")!,
                session: mockSession
            )
        }
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("PrismKitUpd-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        await #expect(throws: UpdateError.self) {
            try await Updater.downloadCandidate(
                from: URL(string: "https://github.com/Ive4/PrismKit/releases/download/v1/PrismKit.dmg")!,
                into: tempDir,
                expectedSize: 100,
                expectedSHA256: nil,
                session: mockSession
            )
        }

        // Valid HTTPS 200 passes preflight
        MockHeadURLProtocol.handler = { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (resp, Data())
        }
        let okURL = try await Updater.preflightHeadRedirectCheck(
            url: URL(string: "https://github.com/Ive4/PrismKit/releases/download/v1/PrismKit.dmg")!,
            session: mockSession
        )
        #expect(okURL?.scheme == "https")
    }

    @MainActor @Test func monotonicTotalBytesAndSyncModelJobsClampUndersizedTotals() async throws {
        // Pure helper checks
        #expect(DownloadEngineService.monotonicTotalBytes(total: 100, completed: 150) == 150)
        #expect(DownloadEngineService.monotonicTotalBytes(total: 200, completed: 150) == 200)
        #expect(DownloadEngineService.monotonicTotalBytes(total: 0, completed: 150) == 0)

        // Native URLSession fallback reports total >= completed even when response exceeds expectedSize
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockHeadURLProtocol.self]
        let mockSession = URLSession(configuration: cfg)
        let payload = Data(repeating: 0x2A, count: 70_000)
        MockHeadURLProtocol.handler = { req in
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "\(payload.count)"]
            )!
            return (resp, payload)
        }
        var dlCfg = DownloadConfig()
        dlCfg.enabled = false // force native URLSession fallback
        let service = DownloadEngineService(configProvider: { dlCfg }, nativeSession: mockSession)
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("PrismKitMono-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let dest = tmpDir.appendingPathComponent("model.gguf")
        let progressLock = NSLock()
        var reported: [(Int64, Int64)] = []
        let result = try await service.downloadFile(
            EngineDownloadRequest(
                taskID: UUID(),
                uris: [URL(string: "https://example.com/model.gguf")!],
                destinationURL: dest,
                originKind: .userManual,
                expectedSize: 1_000, // intentionally undersized
                expectedSHA256: nil
            ),
            onProgress: { _, done, total, _, _ in
                progressLock.withLock {
                    reported.append((done, total))
                }
            }
        )
        #expect(result.bytesWritten == Int64(payload.count))
        let snapshot = progressLock.withLock { reported }
        #expect(!snapshot.isEmpty)
        for (done, total) in snapshot {
            #expect(total >= done, "reported total \(total) < done \(done)")
        }
    }

    @MainActor @Test func magnetConfigSnapshotAndInputHeaderParsers() {
        var cfg = DownloadConfig()
        cfg.enableMagnetBT = true
        let conf = Aria2SidecarManager.buildConfigContents(
            port: 16801,
            secret: Aria2SidecarManager.generateSecretHex(),
            sessionFile: URL(fileURLWithPath: "/tmp/test.session"),
            config: cfg,
            httpProxy: nil
        )
        #expect(conf.contains("seed-time=0"))
        #expect(conf.contains("enable-dht=true"))
        #expect(conf.contains("bt-enable-lpd=true"))
        #expect(conf.contains("enable-peer-exchange=true"))
        #expect(conf.contains("bt-save-metadata=true"))

        let dict: [String: Any] = [
            "gid": "0011223344556677",
            "status": "active",
            "totalLength": "1000",
            "completedLength": "500",
            "downloadSpeed": "2048",
            "connections": "5",
            "numPieces": "4",
            "numSeeders": "3",
            "uploadSpeed": "128",
            "followedBy": ["8899aabbccddeeff"],
            "bittorrent": ["info": ["name": "Ubuntu-ISO"]],
            "files": [
                ["path": "/tmp/a.bin", "length": "500", "completedLength": "500"],
                ["path": "/tmp/b.bin", "length": "500", "completedLength": "0"],
            ],
        ]
        let snap = Aria2SidecarManager.parseTaskSnapshot(dict, secret: "secret")
        #expect(snap?.followedBy == ["8899aabbccddeeff"])
        #expect(snap?.btName == "Ubuntu-ISO")
        #expect(snap?.numSeeders == 3)
        #expect(snap?.uploadSpeed == 128)
        #expect(snap?.completedFileCount == 1)
        #expect(snap?.filePaths.count == 2)

        let raw = """
        https://example.com/a.zip
        magnet:?xt=urn:btih:1234567890abcdef1234567890abcdef12345678&dn=DemoFile
        invalid-line
        """
        let withoutMagnet = DownloadWorkbenchController.parseSupportedInputs(from: raw, allowMagnet: false)
        #expect(withoutMagnet.httpURLs.count == 1)
        #expect(withoutMagnet.magnetURLs.isEmpty)

        let withMagnet = DownloadWorkbenchController.parseSupportedInputs(from: raw, allowMagnet: true)
        #expect(withMagnet.httpURLs.count == 1)
        #expect(withMagnet.magnetURLs.count == 1)
        #expect(DownloadWorkbenchController.magnetDisplayTitle(from: withMagnet.magnetURLs[0]) == "DemoFile")

        let headers = DownloadWorkbenchController.parseCustomHeaders(from: "Referer: https://example.com/\nUser-Agent: Custom\nBad Header: x\n\nEmpty:")
        #expect(headers["Referer"] == "https://example.com/")
        #expect(headers["User-Agent"] == "Custom")
        #expect(headers["Bad Header"] == nil)
        #expect(headers["Empty"] == nil)
    }

    @Test func rateLimitRetryCustomHeadersAndStreamingSHA256() async throws {
        #expect(DownloadEngineService.isRateLimitError(httpStatus: 429, aria2ErrorCode: nil, aria2ErrorMessage: nil))
        #expect(DownloadEngineService.isRateLimitError(httpStatus: nil, aria2ErrorCode: nil, aria2ErrorMessage: "The response status is not successful. status=429"))
        #expect(DownloadEngineService.rateLimitBackoffSeconds(attempt: 0, retryAfterHeader: nil) == 2)
        #expect(DownloadEngineService.rateLimitBackoffSeconds(attempt: 1, retryAfterHeader: nil) == 4)
        #expect(DownloadEngineService.rateLimitBackoffSeconds(attempt: 2, retryAfterHeader: "0") == 0)

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockHeadURLProtocol.self]
        let mockSession = URLSession(configuration: cfg)
        let payload = Data("PrismKit-Download-Check".utf8)
        let validSHA = try await {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("sha-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: tmp) }
            try payload.write(to: tmp)
            return try await DownloadEngineService.computeSHA256(of: tmp)
        }()

        let attemptsLock = NSLock()
        var attempts = 0
        var capturedReferer: String?
        MockHeadURLProtocol.handler = { req in
            let current = attemptsLock.withLock { () -> Int in
                attempts += 1
                capturedReferer = req.value(forHTTPHeaderField: "Referer")
                return attempts
            }
            if current <= 2 {
                let resp = HTTPURLResponse(
                    url: req.url!,
                    statusCode: 429,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Retry-After": "0"]
                )!
                return (resp, Data())
            }
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "\(payload.count)"]
            )!
            return (resp, payload)
        }

        var dlCfg = DownloadConfig()
        dlCfg.enabled = false
        let service = DownloadEngineService(configProvider: { dlCfg }, nativeSession: mockSession)
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("PrismKitRL-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        let dest = tmpDir.appendingPathComponent("payload.bin")
        let okRes = try await service.downloadFile(
            EngineDownloadRequest(
                taskID: UUID(),
                uris: [URL(string: "https://example.com/payload.bin")!],
                destinationURL: dest,
                originKind: .userManual,
                expectedSize: Int64(payload.count),
                expectedSHA256: "sha256:\(validSHA)",
                headers: ["Referer": "https://origin.example/"]
            )
        )
        #expect(okRes.verifiedSHA256 == validSHA)
        #expect(attemptsLock.withLock { attempts } == 3)
        #expect(attemptsLock.withLock { capturedReferer } == "https://origin.example/")

        // Mismatched SHA-256 must throw checksumMismatch
        attemptsLock.withLock { attempts = 2 }
        let badSHA = String(repeating: "0", count: 64)
        await #expect(throws: DownloadEngineError.checksumMismatch(expected: badSHA, actual: validSHA)) {
            _ = try await service.downloadFile(
                EngineDownloadRequest(
                    taskID: UUID(),
                    uris: [URL(string: "https://example.com/payload.bin")!],
                    destinationURL: tmpDir.appendingPathComponent("bad.bin"),
                    originKind: .userManual,
                    expectedSize: Int64(payload.count),
                    expectedSHA256: badSHA
                )
            )
        }
    }

    @MainActor @Test func controllerAutoResumeClipboardDedupeAndExternalTasks() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("PrismKitCtrl-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let storeURL = tmpDir.appendingPathComponent("tasks.json")

        let plainActive = DownloadTaskRecord(
            taskID: UUID(),
            aria2GID: nil,
            originKind: .userManual,
            taskKind: .genericFile,
            title: "plain.zip",
            sourceLabel: "直链",
            sanitizedURL: "https://example.com/plain.zip",
            destinationPath: tmpDir.appendingPathComponent("plain.zip").path,
            engineKind: .nativeURLSession,
            status: .active,
            statusText: nil,
            completedBytes: 0,
            totalBytes: 100,
            bytesPerSec: 0,
            etaSeconds: nil,
            connections: 1,
            bitfield: nil,
            numPieces: 0,
            expectedSHA256: nil,
            verifiedSHA256: nil,
            resumable: true,
            errorCode: nil,
            errorMessage: nil,
            createdAt: Date(),
            updatedAt: Date(),
            childFileCount: 1,
            completedFileCount: 0
        )
        let signedActive = DownloadTaskRecord(
            taskID: UUID(),
            aria2GID: nil,
            originKind: .userManual,
            taskKind: .genericFile,
            title: "signed.zip",
            sourceLabel: "直链",
            sanitizedURL: "https://example.com/signed.zip?token=[REDACTED]",
            destinationPath: tmpDir.appendingPathComponent("signed.zip").path,
            engineKind: .nativeURLSession,
            status: .active,
            statusText: nil,
            completedBytes: 0,
            totalBytes: 100,
            bytesPerSec: 0,
            etaSeconds: nil,
            connections: 1,
            bitfield: nil,
            numPieces: 0,
            expectedSHA256: nil,
            verifiedSHA256: nil,
            resumable: true,
            errorCode: nil,
            errorMessage: nil,
            createdAt: Date(),
            updatedAt: Date(),
            childFileCount: 1,
            completedFileCount: 0
        )
        let reconciled = DownloadWorkbenchController.reconcileOnLoad([plainActive, signedActive], policy: .autoResume)
        #expect(reconciled[0].status == .queued)
        #expect(reconciled[1].status == .paused)

        let persisted = try JSONEncoder().encode([plainActive])
        try persisted.write(to: storeURL)
        #expect(DownloadWorkbenchController.hasAutoResumableTasksOnDisk(persistenceURL: storeURL))

        var cfg = DownloadConfig()
        cfg.enabled = true
        cfg.clipboardDetectionMode = .onAppActivate
        cfg.restartResumePolicy = .keepPaused
        let service = DownloadEngineService(configProvider: { cfg })
        let controller = DownloadWorkbenchController(engine: service, persistenceURL: storeURL)

        let firstDetect = controller.checkClipboardOnAppActivate(pasteboardText: "https://example.com/new.iso", changeCount: 10)
        #expect(firstDetect == "https://example.com/new.iso")
        let duplicateChange = controller.checkClipboardOnAppActivate(pasteboardText: "https://example.com/new.iso", changeCount: 10)
        #expect(duplicateChange == nil)

        // External task tracking lifecycle
        let extID = UUID()
        let extURL = URL(string: "https://github.com/ip7z/7zip/releases/download/26.00/7z2600-mac.tar.xz")!
        controller.beginExternalTask(
            taskID: extID,
            originKind: .archive7zz,
            title: "7z2600-mac.tar.xz",
            sourceLabel: "7zz 引擎",
            url: extURL,
            destinationPath: tmpDir.appendingPathComponent("7z.tar.xz").path,
            expectedSize: 1000,
            expectedSHA256: nil
        )
        #expect(controller.tasks.contains { $0.taskID == extID && $0.originKind == .archive7zz && $0.status == .active })
        controller.markExternalTaskVerifying(taskID: extID)
        #expect(controller.tasks.first { $0.taskID == extID }?.status == .verifying)
        controller.finishExternalTask(
            taskID: extID,
            result: EngineDownloadResult(fileURL: tmpDir.appendingPathComponent("7z.tar.xz"), engineKind: .nativeURLSession, bytesWritten: 1000, httpStatus: 200)
        )
        #expect(controller.tasks.first { $0.taskID == extID }?.status == .completed)
    }

    @MainActor @Test func remoteFilenameParsingAndNativeDownloadResolution() async throws {
        // 1. RFC 5987 filename* takes priority over plain filename
        let rfc5987 = #"attachment; filename="fallback.bin"; filename*=UTF-8''%E4%B8%AD%E6%96%87%20%E6%8A%A5%E5%91%8A.dmg"#
        #expect(DownloadRemoteFilename.parseContentDisposition(rfc5987) == "中文 报告.dmg")

        // 2. HTTPURLResponse ISO-8859-1 mojibake UTF-8 filename recovery
        let rawUTF8 = #"attachment; filename="测试报告 v2.pdf""#
        let latin1Mojibake = String(rawUTF8.utf8.map { Character(UnicodeScalar($0)) })
        #expect(DownloadRemoteFilename.parseContentDisposition(latin1Mojibake) == "测试报告 v2.pdf")

        // 3. RFC 2047 encoded-word filename
        let b64 = Data("季度总结.zip".utf8).base64EncodedString()
        let rfc2047 = "attachment; filename=\"=?UTF-8?B?\(b64)?=\""
        #expect(DownloadRemoteFilename.parseContentDisposition(rfc2047) == "季度总结.zip")

        // 4. Query embedded filenames (S3/OSS & Qiniu)
        let s3 = URL(string: "https://bucket.example/obj?response-content-disposition=attachment%3B%20filename%2A%3DUTF-8%27%27hello%2520world.pkg")!
        #expect(DownloadRemoteFilename.parseQueryEmbeddedFilename(s3) == "hello world.pkg")
        let qiniu = URL(string: "https://cdn.example/hash123?attname=Release-1.0.tar.gz")!
        #expect(DownloadRemoteFilename.parseQueryEmbeddedFilename(qiniu) == "Release-1.0.tar.gz")

        // 5. Redirect final URL overrides generic endpoint name
        let resolvedRedirect = DownloadRemoteFilename.resolve(
            originalURL: URL(string: "https://example.com/releases/latest/download")!,
            finalURL: URL(string: "https://cdn.example.com/files/PrismKit-2.0.dmg")!,
            contentDisposition: nil,
            suggestedFilename: "download",
            fallback: "download"
        )
        #expect(resolvedRedirect == "PrismKit-2.0.dmg")

        // 6. Path traversal sanitization
        #expect(DownloadRemoteFilename.sanitize("../../etc/passwd") == "passwd")

        // 7. Native URLSession download uses Content-Disposition filename and avoids overwriting existing file
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockHeadURLProtocol.self]
        let mockSession = URLSession(configuration: cfg)
        let bodyData = Data("remote-file-body".utf8)
        MockHeadURLProtocol.handler = { req in
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Length": "\(bodyData.count)",
                    "Content-Disposition": rfc5987,
                ]
            )!
            return (resp, bodyData)
        }

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("PrismKitRemoteName-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        // Pre-create collision file to verify auto-rename instead of overwrite
        try Data("existing".utf8).write(to: tmpDir.appendingPathComponent("中文 报告.dmg"))

        var dlCfg = DownloadConfig()
        dlCfg.enabled = false
        dlCfg.defaultDirectory = tmpDir.path
        let service = DownloadEngineService(configProvider: { dlCfg }, nativeSession: mockSession)
        let metaLock = NSLock()
        var metadataUpdates: [(String?, String?)] = []

        let result = try await service.downloadFile(
            EngineDownloadRequest(
                taskID: UUID(),
                uris: [URL(string: "https://example.com/api/download")!],
                destinationURL: tmpDir.appendingPathComponent("download"),
                originKind: .userManual,
                expectedSize: 0,
                expectedSHA256: nil,
                prefersRemoteFilename: true
            ),
            onMetadata: { title, path, _, _ in
                metaLock.withLock {
                    metadataUpdates.append((title, path))
                }
            }
        )
        #expect(result.fileURL.lastPathComponent == "中文 报告 (1).dmg")
        #expect(result.resolvedTitle == "中文 报告 (1).dmg")
        #expect(try Data(contentsOf: result.fileURL) == bodyData)
        #expect(try Data(contentsOf: tmpDir.appendingPathComponent("中文 报告.dmg")) == Data("existing".utf8))
        #expect(metaLock.withLock { metadataUpdates.first?.0 } == "中文 报告 (1).dmg")

        // 8. Controller defaults prefersRemoteFilename = true when customFilename is nil
        let storeURL = tmpDir.appendingPathComponent("tasks.json")
        let ctrl = DownloadWorkbenchController(engine: service, persistenceURL: storeURL)
        let added = ctrl.addManualDownloads(
            urls: [URL(string: "https://example.com/api/download")!],
            destinationDirectory: tmpDir
        )
        #expect(added.count == 1)
        #expect(added[0].prefersRemoteFilename == true)
        let targetID = added[0].taskID
        for _ in 0..<40 {
            if ctrl.tasks.first(where: { $0.taskID == targetID })?.status == .completed { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        let finished = try #require(ctrl.tasks.first(where: { $0.taskID == targetID }))
        #expect(finished.status == .completed)
        #expect(finished.title == "中文 报告 (2).dmg")
        #expect(URL(fileURLWithPath: finished.destinationPath).lastPathComponent == "中文 报告 (2).dmg")
        #expect(finished.prefersRemoteFilename == false)
    }

    @Test func downloadTaskRecordDecodesLegacyJSONWithoutRemoteFilenameFlag() throws {
        let legacyJSON = """
        {
          "taskID": "00000000-0000-0000-0000-000000000001",
          "originKind": "user_manual",
          "taskKind": "genericFile",
          "title": "legacy.bin",
          "sourceLabel": "直链",
          "sanitizedURL": "https://example.com/legacy.bin",
          "destinationPath": "/tmp/legacy.bin",
          "engineKind": "native_url_session",
          "status": "completed",
          "completedBytes": 12,
          "totalBytes": 12,
          "bytesPerSec": 0,
          "connections": 0,
          "numPieces": 0,
          "resumable": true,
          "createdAt": 0,
          "updatedAt": 0,
          "childFileCount": 1,
          "completedFileCount": 1
        }
        """
        let decoded = try JSONDecoder().decode(DownloadTaskRecord.self, from: Data(legacyJSON.utf8))
        #expect(decoded.title == "legacy.bin")
        #expect(decoded.prefersRemoteFilename == false)
    }

    @MainActor @Test func speedHistorySamplingWindowAndIdleDecay() async {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("PrismKitSpark-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let storeURL = tmpDir.appendingPathComponent("tasks.json")
        var cfg = DownloadConfig()
        cfg.enabled = false
        let configSnapshot = cfg
        let controller = DownloadWorkbenchController(
            engine: DownloadEngineService(configProvider: { configSnapshot }),
            persistenceURL: storeURL
        )

        #expect(controller.speedHistory.count == 20)
        #expect(controller.speedHistory.allSatisfy { $0 == 0 })

        controller.globalSpeedBytesPerSec = 5 * 1_048_576
        controller.recordSpeedSample()
        #expect(controller.speedHistory.count == 20)
        #expect(controller.speedHistory.last == 5.0)

        for step in 1...25 {
            controller.globalSpeedBytesPerSec = Int64(step) * 1_048_576
            controller.recordSpeedSample()
        }
        #expect(controller.speedHistory.count == 20)
        #expect(controller.speedHistory.first == 6.0)
        #expect(controller.speedHistory.last == 25.0)

        // Active task speed contributes when higher than globalSpeedBytesPerSec
        let extID = UUID()
        controller.beginExternalTask(
            taskID: extID,
            originKind: .archive7zz,
            title: "7zz.tar.xz",
            sourceLabel: "7zz",
            url: URL(string: "https://example.com/7zz.tar.xz")!,
            destinationPath: tmpDir.appendingPathComponent("7zz.tar.xz").path,
            expectedSize: 1000,
            expectedSHA256: nil
        )
        controller.globalSpeedBytesPerSec = 1 * 1_048_576
        controller.updateExternalTaskProgress(
            taskID: extID,
            badge: SharedDownloadBadgeSnapshot(
                taskID: extID,
                engineKind: .nativeURLSession,
                connections: 1,
                bytesPerSec: 12 * 1_048_576,
                progress: 0.5,
                resumable: false
            ),
            completed: 500,
            total: 1000,
            bitfield: nil,
            numPieces: 0
        )
        controller.recordSpeedSample()
        #expect(controller.speedHistory.last == 12.0)

        // Completing the last active task resets stale speed and records a 0 sample
        controller.finishExternalTask(
            taskID: extID,
            result: EngineDownloadResult(
                fileURL: tmpDir.appendingPathComponent("7zz.tar.xz"),
                engineKind: .nativeURLSession,
                bytesWritten: 1000,
                httpStatus: 200
            )
        )
        #expect(controller.globalSpeedBytesPerSec == 0)
        #expect(controller.activeConnections == 0)
        #expect(controller.speedHistory.last == 0.0)
        #expect(controller.speedHistory.count == 20)

        // pauseAll also resets and appends a 0 sample
        controller.globalSpeedBytesPerSec = 8 * 1_048_576
        controller.recordSpeedSample()
        #expect(controller.speedHistory.last == 8.0)
        await controller.pauseAll()
        #expect(controller.globalSpeedBytesPerSec == 0)
        #expect(controller.activeConnections == 0)
        #expect(controller.speedHistory.last == 0.0)
    }

    @Test func sourceLensMatchingCoversAllOriginsAndBitTorrent() {
        func makeTask(
            origin: DownloadOriginKind,
            sourceLabel: String,
            url: String = "https://example.com/file.bin"
        ) -> DownloadTaskRecord {
            DownloadTaskRecord(
                taskID: UUID(),
                aria2GID: nil,
                originKind: origin,
                taskKind: .genericFile,
                title: "file.bin",
                sourceLabel: sourceLabel,
                sanitizedURL: url,
                destinationPath: "/tmp/file.bin",
                engineKind: .nativeURLSession,
                status: .completed,
                statusText: nil,
                completedBytes: 10,
                totalBytes: 10,
                bytesPerSec: 0,
                etaSeconds: nil,
                connections: 0,
                bitfield: nil,
                numPieces: 0,
                expectedSHA256: nil,
                verifiedSHA256: nil,
                resumable: true,
                errorCode: nil,
                errorMessage: nil,
                createdAt: Date(),
                updatedAt: Date(),
                childFileCount: 1,
                completedFileCount: 1
            )
        }

        let manual = makeTask(origin: .userManual, sourceLabel: "直链")
        let magnet = makeTask(origin: .userManual, sourceLabel: "Magnet", url: "magnet:?xt=urn:btih:1234567890abcdef1234567890abcdef12345678")
        let torrent = makeTask(origin: .userManual, sourceLabel: "Torrent", url: "ubuntu.torrent")
        let model = makeTask(origin: .localModel, sourceLabel: "HuggingFace")
        let appUpdate = makeTask(origin: .appUpdate, sourceLabel: "应用更新")
        let archiveTool = makeTask(origin: .archive7zz, sourceLabel: "7zz")

        #expect(DownloadSourceLens.manual.matches(manual))
        #expect(!DownloadSourceLens.manual.matches(magnet))
        #expect(!DownloadSourceLens.manual.matches(torrent))
        #expect(!DownloadSourceLens.manual.matches(model))
        #expect(!DownloadSourceLens.manual.matches(appUpdate))
        #expect(!DownloadSourceLens.manual.matches(archiveTool))

        #expect(DownloadSourceLens.localModel.matches(model))
        #expect(!DownloadSourceLens.localModel.matches(manual))
        #expect(!DownloadSourceLens.localModel.matches(appUpdate))

        #expect(DownloadSourceLens.system.matches(appUpdate))
        #expect(DownloadSourceLens.system.matches(archiveTool))
        #expect(!DownloadSourceLens.system.matches(manual))
        #expect(!DownloadSourceLens.system.matches(model))

        #expect(DownloadSourceLens.magnet.matches(magnet))
        #expect(DownloadSourceLens.magnet.matches(torrent))
        #expect(!DownloadSourceLens.magnet.matches(manual))
        #expect(!DownloadSourceLens.magnet.matches(model))
    }

    @MainActor @Test func quickAddStateURLAndSHA256Validation() {
        let state = DownloadQuickAddState()
        #expect(state.totalItemCount == 0)
        #expect(!state.hasNonEmptyInvalidLines)
        #expect(!state.isExpectedSHAInvalid)
        #expect(!state.hasCustomOptions)

        // Multi-line HTTP(S) + Magnet parsing
        state.urlsText = """
        https://example.com/a.dmg
        http://example.com/b.zip
        magnet:?xt=urn:btih:1234567890abcdef1234567890abcdef12345678&dn=Ubuntu
        """
        #expect(state.parsedHTTPURLs.count == 2)
        #expect(state.parsedMagnetURLs.count == 1)
        #expect(state.totalItemCount == 3)
        #expect(state.hasMagnetOrTorrent)
        #expect(!state.hasNonEmptyInvalidLines)

        // Invalid line detection
        state.urlsText = "https://example.com/ok.zip\nftp://example.com/bad.zip"
        #expect(state.parsedHTTPURLs.count == 1)
        #expect(state.hasNonEmptyInvalidLines)

        // Single HTTP URL SHA-256 validation (raw hex, sha256: prefix, invalid)
        state.urlsText = "https://example.com/ok.zip"
        #expect(!state.hasNonEmptyInvalidLines)
        let validHex = String(repeating: "a1b2c3d4", count: 8)
        state.expectedSHA256 = validHex
        #expect(!state.isExpectedSHAInvalid)
        #expect(state.hasCustomOptions)

        state.expectedSHA256 = "sha256:\(validHex.uppercased())"
        #expect(!state.isExpectedSHAInvalid)

        state.expectedSHA256 = "not-a-valid-sha"
        #expect(state.isExpectedSHAInvalid)

        // SHA-256 validation is ignored when multiple HTTP URLs are present
        state.urlsText = "https://example.com/1.zip\nhttps://example.com/2.zip"
        #expect(!state.isExpectedSHAInvalid)

        // prefillURLs expands options for multiple URLs; resetAfterSubmit clears transient state
        state.prefillURLs(["https://example.com/x.zip", "https://example.com/y.zip"])
        #expect(state.showOptionsDrawer)
        #expect(state.parsedHTTPURLs.count == 2)

        state.customFilename = "override.zip"
        state.customHeadersText = "Authorization: Bearer token"
        state.selectedTorrentFiles = [URL(fileURLWithPath: "/tmp/demo.torrent")]
        state.resetAfterSubmit()
        #expect(state.urlsText.isEmpty)
        #expect(state.selectedTorrentFiles.isEmpty)
        #expect(state.customFilename.isEmpty)
        #expect(state.expectedSHA256.isEmpty)
        #expect(state.customHeadersText.isEmpty)
        #expect(!state.showOptionsDrawer)
    }
}

private final class UpdaterRedirectBlockDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let from = task.currentRequest?.url ?? task.originalRequest?.url
        completionHandler(Updater.allowedRedirect(from: from, to: request.url) ? request : nil)
    }
}
