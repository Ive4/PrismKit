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
        #expect(cfg.otherGlobalShortcuts(excluding: .openAIWorkbench).contains(dlShortcut))

        // Bitfield sampling
        let record = DownloadTaskRecord(
            taskID: UUID(),
            aria2GID: "abc",
            modelJobID: nil,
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

    @Test func huggingFaceRoutingPreservesThresholdsAndSafetyGates() {
        #expect(!HuggingFaceDownloader.shouldUseSharedEngine(forPath: "tokens.txt", expectedSize: 500_000))
        #expect(!HuggingFaceDownloader.shouldUseSharedEngine(forPath: "model.onnx", expectedSize: 5 * 1024 * 1024))
        #expect(HuggingFaceDownloader.shouldUseSharedEngine(forPath: "model.int8.onnx", expectedSize: 20 * 1024 * 1024))
        #expect(HuggingFaceDownloader.isValidRepoID("csukuangfj/sherpa-onnx-sense-voice"))
        #expect(!HuggingFaceDownloader.isValidRepoID("../evil/repo"))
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

        // syncModelJobs clamps undersized totalBytes on both insert and update paths
        let ctrl = DownloadWorkbenchController(
            engine: service,
            persistenceURL: tmpDir.appendingPathComponent("tasks.json")
        )
        let oversized = AIModelDownloadJob(
            id: UUID().uuidString,
            pullRef: "modelscope.cn/unsloth/Muse-Glimmer-1.5-30B-GGUF:UD-Q4_K_XL",
            source: .modelscope,
            mode: .mirrorDirectImport,
            state: .pulling,
            statusText: "Downloading",
            completedBytes: 16_452_716_156,
            totalBytes: 15_686_273_120,
            bytesPerSec: 1_000,
            etaSeconds: nil,
            errorMessage: nil,
            engine: "reqwest",
            connections: 1,
            resumable: true,
            errorCode: nil,
            aria2GID: nil,
            bitfield: nil,
            numPieces: nil,
            fileCount: 2,
            currentFileIndex: 1
        )
        ctrl.syncModelJobs([oversized])
        #expect(ctrl.tasks.count == 1)
        #expect(ctrl.tasks[0].totalBytes == 16_452_716_156)

        let updatedOversized = AIModelDownloadJob(
            id: oversized.id,
            pullRef: oversized.pullRef,
            source: oversized.source,
            mode: oversized.mode,
            state: .pulling,
            statusText: "Downloading",
            completedBytes: 17_000_000_000,
            totalBytes: 15_686_273_120,
            bytesPerSec: 1_000,
            etaSeconds: nil,
            errorMessage: nil,
            engine: "reqwest",
            connections: 1,
            resumable: true,
            errorCode: nil,
            aria2GID: nil,
            bitfield: nil,
            numPieces: nil,
            fileCount: 2,
            currentFileIndex: 1
        )
        ctrl.syncModelJobs([updatedOversized])
        #expect(ctrl.tasks[0].totalBytes == 17_000_000_000)

        let unknownTotal = AIModelDownloadJob(
            id: UUID().uuidString,
            pullRef: "hf.co/Test/Unknown:Q4_K_M",
            source: .huggingface,
            mode: .mirrorDirectImport,
            state: .pulling,
            statusText: nil,
            completedBytes: 500,
            totalBytes: 0,
            bytesPerSec: 0,
            etaSeconds: nil,
            errorMessage: nil,
            engine: "reqwest",
            connections: 1,
            resumable: true,
            errorCode: nil,
            aria2GID: nil,
            bitfield: nil,
            numPieces: nil,
            fileCount: 1,
            currentFileIndex: 0
        )
        ctrl.syncModelJobs([oversized, unknownTotal])
        let unkRecord = ctrl.tasks.first { $0.modelJobID == unknownTotal.id }
        #expect(unkRecord?.totalBytes == 0)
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
