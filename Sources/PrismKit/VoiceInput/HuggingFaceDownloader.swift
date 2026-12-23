// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation

struct VoiceCuratedHFModel: Identifiable, Equatable, Sendable {
    var id: String { repoID }
    let repoID: String
    let displayName: String
    let architecture: VoiceONNXArchitecture
    let approximateBytes: Int64
    let summary: String
    let languages: String
}

struct VoiceHFRemoteFile: Equatable, Sendable {
    let path: String
    let size: Int64
    let sha256: String?
}

struct VoiceHFRepoInspection: Equatable, Sendable {
    let repoID: String
    let architecture: VoiceONNXArchitecture?
    let files: [VoiceHFRemoteFile]
    let totalBytes: Int64
}

final class HuggingFaceDownloader: @unchecked Sendable {
    static let shared = HuggingFaceDownloader()
    static let officialEndpoint = "https://huggingface.co"
    static let mirrorChinaEndpoint = "https://hf-mirror.com"
    static let acceleratedThresholdBytes: Int64 = 10 * 1024 * 1024

    static let curatedCatalog: [VoiceCuratedHFModel] = [
        VoiceCuratedHFModel(
            repoID: "csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2025-09-09",
            displayName: "SenseVoice Small int8",
            architecture: .senseVoice,
            approximateBytes: 240_000_000,
            summary: L("中英日韩粤混输、出字极快，适合日常高频听写。"),
            languages: "zh/en/ja/ko/yue"
        ),
        VoiceCuratedHFModel(
            repoID: "csukuangfj2/sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25",
            displayName: "Qwen3-ASR 0.6B int8",
            architecture: .qwen3ASR,
            approximateBytes: 720_000_000,
            summary: L("中文与中英混输准确率高，适合口述长句。"),
            languages: "zh/en"
        ),
        VoiceCuratedHFModel(
            repoID: "csukuangfj2/sherpa-onnx-fire-red-asr2-ctc-zh_en-int8-2026-02-25",
            displayName: "FireRedASR2 CTC int8",
            architecture: .fireRedAsrCtc,
            approximateBytes: 560_000_000,
            summary: L("中文与工程英文专有名词表现优秀。"),
            languages: "zh/en"
        ),
        VoiceCuratedHFModel(
            repoID: "csukuangfj/sherpa-onnx-streaming-zipformer-bilingual-zh-en-2023-02-20",
            displayName: L("Zipformer 中英流式双语"),
            architecture: .zipformerStreaming,
            approximateBytes: 210_000_000,
            summary: L("离线真流式，边说边出字预览。"),
            languages: "zh/en"
        ),
        VoiceCuratedHFModel(
            repoID: "csukuangfj/sherpa-onnx-whisper-turbo",
            displayName: "Whisper Large-v3-Turbo",
            architecture: .whisper,
            approximateBytes: 1_050_000_000,
            summary: L("多语种通用离线听写。"),
            languages: "multi"
        ),
        VoiceCuratedHFModel(
            repoID: "csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8",
            displayName: "NeMo Parakeet TDT 0.6B int8",
            architecture: .nemoTransducer,
            approximateBytes: 660_000_000,
            summary: L("英文高速听写，延迟极低。"),
            languages: "en"
        ),
    ]

    private let cancelledRepos = Locked<Set<String>>([])

    static func normalizedBaseURL(_ rawMirror: String) -> String {
        let trimmed = rawMirror.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if trimmed.isEmpty { return officialEndpoint }
        guard let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              url.host != nil else {
            return officialEndpoint
        }
        return trimmed
    }

    static func isValidRepoID(_ repoID: String) -> Bool {
        let trimmed = repoID.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "/")
        guard parts.count == 2 else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._"))
        return parts.allSatisfy { part in
            !part.isEmpty && !part.contains("..") && part.unicodeScalars.allSatisfy { allowed.contains($0) }
        }
    }

    static func sanitizedDirectoryName(for repoID: String) -> String {
        repoID.replacingOccurrences(of: "/", with: "__")
            .replacingOccurrences(of: "..", with: "")
    }

    func cancel(repoID: String) {
        cancelledRepos.update { $0.insert(repoID) }
    }

    func inspectRepo(repoID: String, mirrorURL: String = "") async throws -> VoiceHFRepoInspection {
        guard Self.isValidRepoID(repoID) else {
            throw VoiceASRError.modelMissing(L("无效的 Hugging Face 仓库 ID（需为 owner/repo）。"))
        }
        let base = Self.normalizedBaseURL(mirrorURL)
        guard let apiURL = URL(string: "\(base)/api/models/\(repoID)/tree/main?recursive=true") else {
            throw VoiceASRError.modelMissing(L("无法构建仓库查询地址。"))
        }
        var req = URLRequest(url: apiURL)
        req.timeoutInterval = 20
        req.setValue("PrismKit", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw VoiceASRError.modelMissing("Hugging Face API HTTP \(http.statusCode)")
        }
        guard let rawItems = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw VoiceASRError.modelMissing(L("仓库文件列表格式异常。"))
        }

        let files = Self.selectEssentialFiles(from: rawItems)
        let total = files.reduce(Int64(0)) { $0 + $1.size }
        let names = files.map { URL(fileURLWithPath: $0.path).lastPathComponent.lowercased() }
        let lowerRepo = repoID.lowercased()
        let arch: VoiceONNXArchitecture?
        if lowerRepo.contains("sense-voice") || lowerRepo.contains("sensevoice") {
            arch = .senseVoice
        } else if lowerRepo.contains("qwen3-asr") || names.contains(where: { $0.contains("conv_frontend") }) {
            arch = .qwen3ASR
        } else if lowerRepo.contains("fire-red-asr") {
            arch = .fireRedAsrCtc
        } else if lowerRepo.contains("streaming") && lowerRepo.contains("zipformer") {
            arch = .zipformerStreaming
        } else if lowerRepo.contains("whisper") {
            arch = .whisper
        } else if lowerRepo.contains("parakeet") {
            arch = .nemoTransducer
        } else if lowerRepo.contains("paraformer") {
            arch = .paraformer
        } else {
            arch = nil
        }

        return VoiceHFRepoInspection(repoID: repoID, architecture: arch, files: files, totalBytes: total)
    }

    func downloadModel(
        repoID: String,
        mirrorURL: String = "",
        modelsRoot: URL = VoicePaths.managedModelsDirectory(),
        onSnapshot: (@Sendable (SharedDownloadBadgeSnapshot?) -> Void)? = nil,
        progress: @escaping @Sendable (Double, String) -> Void
    ) async throws -> URL {
        cancelledRepos.update { $0.remove(repoID) }
        let inspection = try await inspectRepo(repoID: repoID, mirrorURL: mirrorURL)
        guard !inspection.files.isEmpty else {
            throw VoiceASRError.modelMissing(L("仓库中未发现可下载的 ONNX 模型文件。"))
        }

        let base = Self.normalizedBaseURL(mirrorURL)
        let destDir = modelsRoot.appendingPathComponent(Self.sanitizedDirectoryName(for: repoID), isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)

        let totalBytes = max(Int64(1), inspection.totalBytes)
        var completedBytes: Int64 = 0

        for file in inspection.files {
            if cancelledRepos.get().contains(repoID) {
                throw VoiceASRError.cancelled
            }
            guard !file.path.contains(".."), !file.path.hasPrefix("/") else { continue }
            let targetURL = destDir.appendingPathComponent(file.path)
            let partURL = destDir.appendingPathComponent("\(file.path).part")
            try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)

            if fm.fileExists(atPath: targetURL.path),
               let existingSize = try? targetURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
               Int64(existingSize) == file.size || file.size == 0 {
                completedBytes += file.size
                progress(min(1.0, Double(completedBytes) / Double(totalBytes)), file.path)
                continue
            }

            guard let encodedPath = file.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                  let downloadURL = URL(string: "\(base)/\(repoID)/resolve/main/\(encodedPath)") else {
                continue
            }
            let baseCompletedBytes = completedBytes
            try await downloadFileWithEngineOrFallback(
                from: downloadURL,
                to: targetURL,
                partURL: partURL,
                expectedSize: file.size,
                expectedSHA256: file.sha256,
                repoID: repoID,
                onSnapshot: onSnapshot
            ) { fileBytes in
                let overall = min(1.0, Double(baseCompletedBytes + fileBytes) / Double(totalBytes))
                progress(overall, file.path)
            }
            completedBytes += file.size
        }

        progress(1.0, repoID)
        return destDir
    }

    static func deleteManagedModel(at modelURL: URL, modelsRoot: URL = VoicePaths.managedModelsDirectory()) throws {
        let stdRoot = modelsRoot.standardizedFileURL.path
        let stdTarget = modelURL.standardizedFileURL.path
        guard stdTarget.hasPrefix(stdRoot + "/"), stdTarget != stdRoot else {
            throw VoiceASRError.modelMissing(L("仅允许删除 PrismKit 托管下载的模型目录。"))
        }
        try FileManager.default.removeItem(at: modelURL)
    }

    private static func selectEssentialFiles(from rawItems: [[String: Any]]) -> [VoiceHFRemoteFile] {
        var candidates: [VoiceHFRemoteFile] = []
        for item in rawItems {
            guard (item["type"] as? String) == "file",
                  let path = item["path"] as? String,
                  !path.contains("test_wavs/"),
                  !path.hasSuffix(".md") else {
                continue
            }
            let lower = path.lowercased()
            let keep = lower.hasSuffix(".onnx")
                || lower.hasSuffix("tokens.txt")
                || lower.hasSuffix("vocab.json")
                || lower.hasSuffix("config.json")
                || lower.hasSuffix("tokenizer.json")
                || lower.contains("tokenizer/")
            guard keep else { continue }
            let lfs = item["lfs"] as? [String: Any]
            let size = (lfs?["size"] as? NSNumber)?.int64Value ?? (item["size"] as? NSNumber)?.int64Value ?? 0
            let sha = (lfs?["oid"] as? String)?.lowercased()
            candidates.append(VoiceHFRemoteFile(path: path, size: size, sha256: sha))
        }

        // 若同一文件同时提供 .int8.onnx 与 fp32 .onnx，只保留体积更小的 int8 版。
        let int8Stems = Set(candidates.compactMap { file -> String? in
            let lower = file.path.lowercased()
            guard lower.hasSuffix(".int8.onnx") else { return nil }
            return String(lower.dropLast(".int8.onnx".count))
        })
        return candidates.filter { file in
            let lower = file.path.lowercased()
            if lower.hasSuffix(".onnx") && !lower.hasSuffix(".int8.onnx") {
                let stem = String(lower.dropLast(".onnx".count))
                return !int8Stems.contains(stem)
            }
            return true
        }
    }

    static func shouldUseSharedEngine(forPath path: String, expectedSize: Int64) -> Bool {
        path.lowercased().hasSuffix(".onnx") && expectedSize >= acceleratedThresholdBytes
    }

    func downloadFileWithEngineOrFallback(
        from url: URL,
        to targetURL: URL,
        partURL: URL,
        expectedSize: Int64,
        expectedSHA256: String?,
        repoID: String,
        engine: DownloadEngineService = .shared,
        onSnapshot: (@Sendable (SharedDownloadBadgeSnapshot?) -> Void)? = nil,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        if Self.shouldUseSharedEngine(forPath: targetURL.lastPathComponent, expectedSize: expectedSize),
           engine.canUseAria2() {
            do {
                let req = EngineDownloadRequest(
                    taskID: UUID(),
                    uris: [url],
                    destinationURL: partURL,
                    originKind: .voiceONNX,
                    expectedSize: expectedSize,
                    expectedSHA256: expectedSHA256,
                    maxConnections: 6,
                    minSplitSize: "8M",
                    allowResume: true,
                    allowSessionSave: true
                )
                _ = try await engine.downloadFile(req, onProgress: { badge, done, _, _, _ in
                    onSnapshot?(badge)
                    onProgress(done)
                })
                onSnapshot?(nil)
                if cancelledRepos.get().contains(repoID) {
                    throw VoiceASRError.cancelled
                }
                try finalizeFile(
                    partURL: partURL,
                    targetURL: targetURL,
                    expectedSize: expectedSize,
                    expectedSHA256: expectedSHA256
                )
                return
            } catch is CancellationError {
                onSnapshot?(nil)
                throw VoiceASRError.cancelled
            } catch VoiceASRError.cancelled {
                onSnapshot?(nil)
                throw VoiceASRError.cancelled
            } catch {
                onSnapshot?(nil)
                Log.voice.warning("Shared aria2 download failed for \(targetURL.lastPathComponent, privacy: .public), falling back to URLSession: \(DownloadRedactor.redact(error.localizedDescription), privacy: .public)")
            }
        }
        let nativeTaskID = UUID()
        try await downloadFileWithResume(
            from: url,
            to: targetURL,
            partURL: partURL,
            expectedSize: expectedSize,
            expectedSHA256: expectedSHA256,
            repoID: repoID
        ) { fileBytes in
            let frac = expectedSize > 0 ? min(1.0, Double(fileBytes) / Double(expectedSize)) : 0.0
            onSnapshot?(SharedDownloadBadgeSnapshot(
                taskID: nativeTaskID,
                engineKind: .nativeURLSession,
                connections: 1,
                bytesPerSec: 0,
                progress: frac,
                resumable: true
            ))
            onProgress(fileBytes)
        }
        onSnapshot?(nil)
    }

    private func downloadFileWithResume(
        from url: URL,
        to targetURL: URL,
        partURL: URL,
        expectedSize: Int64,
        expectedSHA256: String?,
        repoID: String,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        let fm = FileManager.default
        var existingBytes: Int64 = 0
        if fm.fileExists(atPath: partURL.path) {
            existingBytes = Int64((try? partURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 300
        req.setValue("PrismKit", forHTTPHeaderField: "User-Agent")
        if existingBytes > 0 {
            req.setValue("bytes=\(existingBytes)-", forHTTPHeaderField: "Range")
        }

        let (asyncBytes, response) = try await URLSession.shared.bytes(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 416 && expectedSize > 0 && existingBytes >= expectedSize {
            try finalizeFile(partURL: partURL, targetURL: targetURL, expectedSize: expectedSize, expectedSHA256: expectedSHA256)
            return
        }
        guard (200..<300).contains(status) else {
            throw VoiceASRError.modelMissing("HTTP \(status) for \(targetURL.lastPathComponent)")
        }

        let appendMode = (status == 206 && existingBytes > 0)
        if !appendMode {
            existingBytes = 0
            fm.createFile(atPath: partURL.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: partURL)
        defer { try? handle.close() }
        if appendMode {
            try handle.seekToEnd()
        }

        var chunk = Data()
        chunk.reserveCapacity(65_536)
        var writtenTotal = existingBytes

        for try await byte in asyncBytes {
            if cancelledRepos.get().contains(repoID) {
                throw VoiceASRError.cancelled
            }
            chunk.append(byte)
            if chunk.count >= 65_536 {
                try handle.write(contentsOf: chunk)
                writtenTotal += Int64(chunk.count)
                chunk.removeAll(keepingCapacity: true)
                onProgress(writtenTotal)
            }
        }
        if !chunk.isEmpty {
            try handle.write(contentsOf: chunk)
            writtenTotal += Int64(chunk.count)
            onProgress(writtenTotal)
        }
        try handle.close()

        try finalizeFile(partURL: partURL, targetURL: targetURL, expectedSize: expectedSize, expectedSHA256: expectedSHA256)
    }

    private func finalizeFile(partURL: URL, targetURL: URL, expectedSize: Int64, expectedSHA256: String?) throws {
        let fm = FileManager.default
        let actualSize = Int64((try? partURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        if expectedSize > 0 && actualSize != expectedSize {
            throw VoiceASRError.modelMissing(L("文件大小校验失败：%@", targetURL.lastPathComponent))
        }
        if let expectedSHA256, expectedSHA256.count == 64 {
            let actualSHA = try sha256OfFile(at: partURL)
            guard actualSHA == expectedSHA256 else {
                try? fm.removeItem(at: partURL)
                throw VoiceASRError.modelMissing(L("文件校验和（SHA-256）不匹配：%@", targetURL.lastPathComponent))
            }
        }
        if fm.fileExists(atPath: targetURL.path) {
            try fm.removeItem(at: targetURL)
        }
        try fm.moveItem(at: partURL, to: targetURL)
    }

    private func sha256OfFile(at url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
