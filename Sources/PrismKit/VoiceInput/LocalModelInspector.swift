// SPDX-License-Identifier: MIT

import Foundation

struct VoiceModelInspectionResult: Equatable, Sendable {
    var rootPath: String
    var displayName: String
    var architecture: VoiceONNXArchitecture?
    var files: VoiceONNXModelFiles
    var sizeBytes: Int64
    var isExcludedNonASR: Bool
    var exclusionReason: String?
    var missingFiles: [String]
    var summary: String

    var isReady: Bool {
        guard let architecture, architecture != .unsupportedFormat, !isExcludedNonASR else {
            return false
        }
        return missingFiles.isEmpty
    }
}

enum LocalModelInspector {
    private static let ttsExcludedNames = ["supertonic", "kokoro", "vits", "matcha", "melotts", "piper-"]
    private static let ttsMarkerFiles: Set<String> = [
        "tts.json", "voice.bin", "unicode_indexer.bin",
    ]
    private static let nlpExcludedNameTokens = [
        "bge-", "modernbert", "kompress", "rerank", "embedding", "e5-", "mpnet", "roberta",
    ]
    private static let nlpExcludedModelTypes: Set<String> = [
        "bert", "modernbert", "roberta", "xlm-roberta", "mpnet", "deberta",
        "deberta-v2", "distilbert", "bge", "llama", "qwen2", "qwen3", "mistral",
        "gemma", "phi", "gpt2", "gpt_neox", "opt", "electra",
    ]

    static func inspect(
        path: String,
        displayNameOverride: String? = nil,
        overrideArchitecture: VoiceONNXArchitecture? = nil,
        overrides: VoiceModelFileOverrides = VoiceModelFileOverrides()
    ) -> VoiceModelInspectionResult {
        let fm = FileManager.default
        let inputURL = URL(fileURLWithPath: path).standardizedFileURL
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: inputURL.path, isDirectory: &isDir) else {
            return VoiceModelInspectionResult(
                rootPath: inputURL.path,
                displayName: displayNameOverride ?? inputURL.lastPathComponent,
                architecture: overrideArchitecture,
                files: VoiceONNXModelFiles(),
                sizeBytes: 0,
                isExcludedNonASR: false,
                exclusionReason: nil,
                missingFiles: [L("原文件或目录已缺失")],
                summary: L("原文件或目录已缺失")
            )
        }

        let effectiveDir = resolveEffectiveDirectory(for: inputURL, isDirectory: isDir.boolValue)
        let dirName = effectiveDir.lastPathComponent
        let rawName = inputURL.lastPathComponent
        let displayName = (displayNameOverride?.isEmpty == false ? displayNameOverride! : prettyName(for: rawName == dirName ? rawName : inputURL.lastPathComponent))
        let entries = collectEntries(in: effectiveDir, maxDepth: 2)
        let totalSize = directoryOrFileSize(at: effectiveDir)

        // 手动指定架构时跳过自动排除，仅做必需文件核对。
        if overrideArchitecture == nil, let exclusion = detectNonASRExclusion(dirName: inputURL.lastPathComponent, entries: entries, rootURL: effectiveDir) {
            return VoiceModelInspectionResult(
                rootPath: inputURL.path,
                displayName: displayName,
                architecture: nil,
                files: VoiceONNXModelFiles(),
                sizeBytes: totalSize,
                isExcludedNonASR: true,
                exclusionReason: exclusion,
                missingFiles: [],
                summary: exclusion
            )
        }

        // 检查 Whisper ggml-*.bin 等非 ONNX 格式。
        if overrideArchitecture == nil,
           let ggmlFile = entries.first(where: { $0.lastPathComponent.lowercased().hasPrefix("ggml-") && $0.pathExtension.lowercased() == "bin" }) {
            return VoiceModelInspectionResult(
                rootPath: inputURL.path,
                displayName: displayName,
                architecture: .unsupportedFormat,
                files: VoiceONNXModelFiles(model: ggmlFile.path),
                sizeBytes: totalSize,
                isExcludedNonASR: false,
                exclusionReason: nil,
                missingFiles: [],
                summary: L("检测到 GGML 格式（%@），当前 ONNX 引擎暂不支持直接加载。", ggmlFile.lastPathComponent)
            )
        }

        let architecture = overrideArchitecture ?? inferArchitecture(dirName: inputURL.lastPathComponent, entries: entries)
        guard let architecture else {
            return VoiceModelInspectionResult(
                rootPath: inputURL.path,
                displayName: displayName,
                architecture: nil,
                files: VoiceONNXModelFiles(),
                sizeBytes: totalSize,
                isExcludedNonASR: false,
                exclusionReason: nil,
                missingFiles: [L("未能自动识别架构")],
                summary: L("未能自动识别模型架构，请手动指定类型与文件。")
            )
        }

        if architecture == .unsupportedFormat {
            return VoiceModelInspectionResult(
                rootPath: inputURL.path,
                displayName: displayName,
                architecture: .unsupportedFormat,
                files: VoiceONNXModelFiles(),
                sizeBytes: totalSize,
                isExcludedNonASR: false,
                exclusionReason: nil,
                missingFiles: [],
                summary: L("当前格式暂不支持。")
            )
        }

        let files = resolveFiles(for: architecture, entries: entries, rootURL: effectiveDir, overrides: overrides)
        let missing = missingRequiredFiles(for: architecture, files: files)
        let summary: String
        if missing.isEmpty {
            let text = L("已识别为 %@，所需文件齐全。", architecture.title)
            summary = text
        } else {
            let text = L("已识别为 %@，缺少：%@", architecture.title, missing.joined(separator: ", "))
            summary = text
        }

        return VoiceModelInspectionResult(
            rootPath: inputURL.path,
            displayName: displayName,
            architecture: architecture,
            files: files,
            sizeBytes: totalSize,
            isExcludedNonASR: false,
            exclusionReason: nil,
            missingFiles: missing,
            summary: summary
        )
    }

    private static func resolveEffectiveDirectory(for url: URL, isDirectory: Bool) -> URL {
        guard isDirectory else { return url.deletingLastPathComponent() }
        let fm = FileManager.default
        let snapshots = url.appendingPathComponent("snapshots", isDirectory: true)
        if let kids = try? fm.contentsOfDirectory(at: snapshots, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            let dirs = kids.filter {
                (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            }
            if let newest = dirs.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }).first {
                return newest
            }
        }
        return url
    }

    private static func collectEntries(in root: URL, maxDepth: Int) -> [URL] {
        let fm = FileManager.default
        var results: [URL] = []
        func walk(_ dir: URL, depth: Int) {
            guard depth <= maxDepth,
                  let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
                return
            }
            for item in items {
                results.append(item)
                if depth < maxDepth, (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    walk(item, depth: depth + 1)
                }
            }
        }
        walk(root, depth: 0)
        return results
    }

    private static func detectNonASRExclusion(dirName: String, entries: [URL], rootURL: URL) -> String? {
        let lowerDir = dirName.lowercased()
        let lowerFiles = Set(entries.map { $0.lastPathComponent.lowercased() })

        // TTS 排他规则（包括 OpenBot supertonic-3-int8）。
        if ttsExcludedNames.contains(where: { lowerDir.contains($0) })
            || lowerDir.hasSuffix("-tts")
            || lowerDir.contains("_tts_")
            || !lowerFiles.isDisjoint(with: ttsMarkerFiles)
            || lowerFiles.contains(where: { $0.contains("vocoder") || $0.contains("duration_predictor") || $0.contains("vector_estimator") }) {
            return L("语音合成（TTS）模型，已自动排除。")
        }

        // NLP / 向量 / 压缩模型排他规则。
        if nlpExcludedNameTokens.contains(where: { lowerDir.contains($0) }) {
            return L("文本向量或非语音模型，已自动排除。")
        }
        if let configURL = entries.first(where: { $0.lastPathComponent.lowercased() == "config.json" }),
           let data = try? Data(contentsOf: configURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let modelType = (json["model_type"] as? String)?.lowercased(),
               nlpExcludedModelTypes.contains(modelType) {
                return L("非语音模型（%@），已自动排除。", modelType)
            }
            if let archs = json["architectures"] as? [String] {
                let joined = archs.joined(separator: " ").lowercased()
                if joined.contains("bert") || joined.contains("embedding") || joined.contains("causallm") || joined.contains("sequenceclassification") {
                    return L("非语音模型，已自动排除。")
                }
            }
        }
        _ = rootURL
        return nil
    }

    private static func inferArchitecture(dirName: String, entries: [URL]) -> VoiceONNXArchitecture? {
        let lowerDir = dirName.lowercased()
        let lowerNames = entries.map { $0.lastPathComponent.lowercased() }
        let onnxNames = lowerNames.filter { $0.hasSuffix(".onnx") }

        if lowerDir.contains("qwen3-asr") || lowerDir.contains("qwen3_asr")
            || onnxNames.contains(where: { $0.contains("conv_frontend") }) {
            return .qwen3ASR
        }
        if lowerDir.contains("fire-red-asr") || lowerDir.contains("fireredasr") || lowerDir.contains("fire_red_asr") {
            let hasEncDec = onnxNames.contains(where: { $0.contains("encoder") }) && onnxNames.contains(where: { $0.contains("decoder") })
            return hasEncDec ? .fireRedAsrEncDec : .fireRedAsrCtc
        }
        if lowerDir.contains("sense-voice") || lowerDir.contains("sensevoice") || lowerDir.contains("sense_voice") {
            return .senseVoice
        }
        if lowerDir.contains("whisper")
            || (onnxNames.contains(where: { $0.contains("encoder") }) && onnxNames.contains(where: { $0.contains("decoder") }) && !onnxNames.contains(where: { $0.contains("joiner") })) {
            return .whisper
        }
        if lowerDir.contains("parakeet") || lowerDir.contains("nemo-transducer") || lowerDir.contains("nemo_transducer") {
            return .nemoTransducer
        }
        if lowerDir.contains("streaming") && (lowerDir.contains("zipformer") || onnxNames.contains(where: { $0.contains("joiner") })) {
            return .zipformerStreaming
        }
        if lowerDir.contains("paraformer") {
            return .paraformer
        }
        if onnxNames.contains(where: { $0.contains("encoder") })
            && onnxNames.contains(where: { $0.contains("decoder") })
            && onnxNames.contains(where: { $0.contains("joiner") }) {
            return lowerDir.contains("streaming") ? .zipformerStreaming : .nemoTransducer
        }
        return nil
    }

    private static func resolveFiles(
        for arch: VoiceONNXArchitecture,
        entries: [URL],
        rootURL: URL,
        overrides: VoiceModelFileOverrides
    ) -> VoiceONNXModelFiles {
        let onnx = entries.filter { $0.pathExtension.lowercased() == "onnx" }
        let pickONNX: ([String]) -> String? = { keywords in
            let matched = onnx.filter { url in
                let lower = url.lastPathComponent.lowercased()
                return keywords.allSatisfy { lower.contains($0) }
            }
            return preferInt8(matched)?.path
        }

        let defaultTokens = entries.first {
            let n = $0.lastPathComponent.lowercased()
            return n == "tokens.txt" || n.hasSuffix("-tokens.txt") || n.hasSuffix("_tokens.txt")
        }?.path

        var files = VoiceONNXModelFiles()
        files.tokens = nonEmpty(overrides.tokens) ?? defaultTokens

        switch arch {
        case .senseVoice, .fireRedAsrCtc, .paraformer:
            files.model = nonEmpty(overrides.model)
                ?? pickONNX(["model"])
                ?? preferInt8(onnx)?.path
        case .qwen3ASR:
            files.convFrontend = nonEmpty(overrides.convFrontend) ?? pickONNX(["conv_frontend"]) ?? pickONNX(["conv-frontend"])
            files.encoder = nonEmpty(overrides.encoder) ?? pickONNX(["encoder"])
            files.decoder = nonEmpty(overrides.decoder) ?? pickONNX(["decoder"])
            let tokDir = entries.first { $0.lastPathComponent.lowercased() == "tokenizer" }?.path
            let hasVocab = entries.contains { $0.lastPathComponent.lowercased() == "vocab.json" }
            files.tokenizer = nonEmpty(overrides.tokenizer) ?? tokDir ?? (hasVocab ? rootURL.path : nil)
        case .fireRedAsrEncDec, .whisper:
            files.encoder = nonEmpty(overrides.encoder) ?? pickONNX(["encoder"])
            files.decoder = nonEmpty(overrides.decoder) ?? pickONNX(["decoder"])
        case .zipformerStreaming:
            files.encoder = nonEmpty(overrides.encoder) ?? pickONNX(["encoder"])
            files.decoder = nonEmpty(overrides.decoder) ?? pickONNX(["decoder"])
            files.joiner = nonEmpty(overrides.joiner) ?? pickONNX(["joiner"])
        case .nemoTransducer:
            files.encoder = nonEmpty(overrides.encoder) ?? pickONNX(["encoder"])
            files.decoder = nonEmpty(overrides.decoder) ?? pickONNX(["decoder"])
            files.joiner = nonEmpty(overrides.joiner) ?? pickONNX(["joiner"])
            files.modelTypeHint = "nemo_transducer"
        case .unsupportedFormat:
            break
        }
        return files
    }

    private static func missingRequiredFiles(for arch: VoiceONNXArchitecture, files: VoiceONNXModelFiles) -> [String] {
        var missing: [String] = []
        let exists: (String?) -> Bool = { path in
            guard let path, !path.isEmpty else { return false }
            return FileManager.default.fileExists(atPath: path)
        }
        switch arch {
        case .senseVoice, .fireRedAsrCtc, .paraformer:
            if !exists(files.model) { missing.append("model.onnx") }
            if !exists(files.tokens) { missing.append("tokens.txt") }
        case .qwen3ASR:
            if !exists(files.convFrontend) { missing.append("conv_frontend.onnx") }
            if !exists(files.encoder) { missing.append("encoder.onnx") }
            if !exists(files.decoder) { missing.append("decoder.onnx") }
            if !exists(files.tokenizer) { missing.append("tokenizer/") }
        case .fireRedAsrEncDec, .whisper:
            if !exists(files.encoder) { missing.append("encoder.onnx") }
            if !exists(files.decoder) { missing.append("decoder.onnx") }
            if !exists(files.tokens) { missing.append("tokens.txt") }
        case .zipformerStreaming, .nemoTransducer:
            if !exists(files.encoder) { missing.append("encoder.onnx") }
            if !exists(files.decoder) { missing.append("decoder.onnx") }
            if !exists(files.joiner) { missing.append("joiner.onnx") }
            if !exists(files.tokens) { missing.append("tokens.txt") }
        case .unsupportedFormat:
            break
        }
        return missing
    }

    private static func preferInt8(_ urls: [URL]) -> URL? {
        if let int8 = urls.first(where: { $0.lastPathComponent.lowercased().contains(".int8.") }) {
            return int8
        }
        return urls.sorted { $0.lastPathComponent < $1.lastPathComponent }.first
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func prettyName(for raw: String) -> String {
        if raw.hasPrefix("models--") {
            let trimmed = raw.dropFirst("models--".count)
            return trimmed.replacingOccurrences(of: "--", with: "/")
        }
        return raw
    }

    static func directoryOrFileSize(at url: URL) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            return Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else {
            return 0
        }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            if let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               values.isRegularFile == true {
                total += Int64(values.fileSize ?? 0)
            }
        }
        return total
    }
}
