// SPDX-License-Identifier: MIT

import Foundation

// MARK: - Model Capabilities & Filters

enum LocalModelCapability: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case text
    case vision
    case audio
    case reasoning
    case tools
    case code
    case embedding
    case imageGeneration = "image_generation"

    var id: Self { self }

    var title: String {
        switch self {
        case .text: L("文本")
        case .vision: L("视觉")
        case .audio: L("语音")
        case .reasoning: L("推理")
        case .tools: L("工具")
        case .code: L("编程")
        case .embedding: L("向量")
        case .imageGeneration: L("生图")
        }
    }

    var symbol: String {
        switch self {
        case .text: "text.alignleft"
        case .vision: "eye.fill"
        case .audio: "waveform"
        case .reasoning: "brain.head.profile"
        case .tools: "wrench.and.screwdriver.fill"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .embedding: "point.3.connected.trianglepath.dotted"
        case .imageGeneration: "photo.fill"
        }
    }

    var beginnerDescription: String {
        switch self {
        case .text: L("适合日常聊天、写作、总结与翻译")
        case .vision: L("能看懂图片、截图和文档内容（VL / VLM / 多模态）")
        case .audio: L("支持语音识别（ASR）、语音合成（TTS）或原生语音对话")
        case .reasoning: L("回答前会进行多步思考链推导，适合复杂逻辑与数学")
        case .tools: L("支持函数调用与结构化工具使用，适合 Agent 与自动化")
        case .code: L("针对代码生成、补全与排障做过专门训练")
        case .embedding: L("用于文本向量化或重排检索（RAG），不能直接用来聊天")
        case .imageGeneration: L("用于文生图/图像编辑，不属于常规文本聊天模型")
        }
    }

    var searchKeywords: [String] {
        let inputKeywords: [String]
        switch self {
        case .text: inputKeywords = ["文本", "text", "chat", "llm", "聊天", "对话"]
        case .vision: inputKeywords = ["视觉", "vision", "vlm", "vl", "多模态", "multimodal", "图片", "ocr"]
        case .audio: inputKeywords = ["语音", "audio", "speech", "asr", "tts", "whisper", "声音", "音频", "omni"]
        case .reasoning: inputKeywords = ["推理", "reasoning", "thinking", "思考", "r1", "qwq", "qvq"]
        case .tools: inputKeywords = ["工具", "tool", "tools", "function", "函数", "agent"]
        case .code: inputKeywords = ["编程", "code", "coding", "coder", "代码"]
        case .embedding: inputKeywords = ["向量", "embedding", "embed", "rerank", "重排", "rag"]
        case .imageGeneration: inputKeywords = ["生图", "image", "flux", "sdxl", "diffusers", "文生图", "画图"]
        }
        return inputKeywords
    }
}

enum LocalModelCapabilityFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case text
    case vision
    case audio
    case reasoning
    case tools
    case code
    case embedding
    case imageGeneration = "image_generation"

    var id: Self { self }

    var capability: LocalModelCapability? {
        switch self {
        case .all: nil
        case .text: .text
        case .vision: .vision
        case .audio: .audio
        case .reasoning: .reasoning
        case .tools: .tools
        case .code: .code
        case .embedding: .embedding
        case .imageGeneration: .imageGeneration
        }
    }

    var title: String {
        capability?.title ?? L("全部")
    }

    var symbol: String? {
        capability?.symbol
    }

    func matches(_ capabilities: [LocalModelCapability]) -> Bool {
        guard let target = capability else { return true }
        return capabilities.contains(target)
    }
}

// MARK: - Dense vs MoE Architecture Density

enum LocalModelDensity: String, Codable, Equatable, Hashable, Sendable {
    case dense
    case moe
    case unknown

    var title: String {
        switch self {
        case .dense: L("稠密")
        case .moe: L("MoE 稀疏")
        case .unknown: L("未识别")
        }
    }

    func badgeText(
        activeParameterSize: String? = nil,
        expertCount: Int? = nil,
        activeExpertCount: Int? = nil
    ) -> String? {
        switch self {
        case .dense:
            return L("稠密")
        case .moe:
            if let active = activeParameterSize, !active.isEmpty {
                return "MoE · \(active)"
            }
            if let total = expertCount, total > 1, let used = activeExpertCount, used > 0 {
                return "MoE · \(used)/\(total)E"
            }
            return "MoE"
        case .unknown:
            return nil
        }
    }

    func detailSummary(
        activeParameterSize: String? = nil,
        expertCount: Int? = nil,
        activeExpertCount: Int? = nil
    ) -> String {
        switch self {
        case .dense:
            return L("稠密（Dense · 每次全参激活）")
        case .moe:
            var parts: [String] = [L("MoE 稀疏（混合专家）")]
            if let active = activeParameterSize, !active.isEmpty {
                parts.append(L("激活 %@", active))
            }
            if let total = expertCount, total > 1 {
                if let used = activeExpertCount, used > 0 {
                    parts.append(L("专家 %ld/%ld", used, total))
                } else {
                    parts.append(L("%ld 专家", total))
                }
            }
            return parts.joined(separator: " · ")
        case .unknown:
            return L("未识别（可按体积估算内存）")
        }
    }

    var beginnerDescription: String {
        switch self {
        case .dense:
            return L("稠密模型（Dense）：每次推理都会调用全部参数。同体积下输出稳定、部署简单，内存占用与生成速度直观对应。")
        case .moe:
            return L("非稠密 / MoE（混合专家）：每次只激活一部分专家参数（如 30B-A3B 表示总参数 30B、实际每次激活 3B）。内存仍按总参数占用，但生成速度更快。")
        case .unknown:
            return L("暂未从权重元数据或名称中识别出稠密或 MoE 结构。")
        }
    }

    var searchKeywords: [String] {
        let inputKeywords: [String]
        switch self {
        case .dense: inputKeywords = ["稠密", "dense", "全参"]
        case .moe: inputKeywords = ["moe", "稀疏", "非稠密", "混合专家", "sparse", "mixture"]
        case .unknown: inputKeywords = []
        }
        return inputKeywords
    }
}

// MARK: - Model Variant Traits

enum LocalModelTrait: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case instruct
    case base
    case distill
    case uncensored

    var id: Self { self }

    var title: String {
        switch self {
        case .instruct: L("对话版")
        case .base: L("基座")
        case .distill: L("蒸馏")
        case .uncensored: L("无审查")
        }
    }

    var symbol: String {
        switch self {
        case .instruct: "bubble.left.and.bubble.right.fill"
        case .base: "cube.fill"
        case .distill: "drop.fill"
        case .uncensored: "lock.open.fill"
        }
    }

    var isWarning: Bool {
        self == .base
    }

    var beginnerDescription: String {
        switch self {
        case .instruct: L("已完成指令/对话微调，开箱即可聊天与听从指令（新手首选）")
        case .base: L("未经过对话微调的原始续写基座模型，不适合直接聊天")
        case .distill: L("从更大模型蒸馏而来的轻量版本，体积更小、推理更快")
        case .uncensored: L("移除了部分安全拒答限制的微调版本，请注意使用场景")
        }
    }

    var searchKeywords: [String] {
        let inputKeywords: [String]
        switch self {
        case .instruct: inputKeywords = ["对话", "对话版", "instruct", "chat", "指令"]
        case .base: inputKeywords = ["基座", "base", "预训练", "pretrain", "续写"]
        case .distill: inputKeywords = ["蒸馏", "distill", "distilled"]
        case .uncensored: inputKeywords = ["无审查", "uncensored", "abliterated", "heretic"]
        }
        return inputKeywords
    }
}

// MARK: - Profile & Classification Signals

struct LocalModelProfile: Equatable, Sendable {
    var capabilities: [LocalModelCapability]
    var density: LocalModelDensity
    var activeParameterSize: String?
    var expertCount: Int?
    var activeExpertCount: Int?
    var traits: [LocalModelTrait]
}

struct LocalModelClassificationSignals: Sendable {
    var name: String
    var repoID: String? = nil
    var architecture: String? = nil
    var architectures: [String] = []
    var pipelineTag: String? = nil
    var tags: [String] = []
    var finetuneHint: String? = nil
    var hasVisionConfig: Bool = false
    var hasMMProj: Bool = false
    var isLocalGGUFWithoutMMProj: Bool = false
    var hasAudioConfig: Bool = false
    var hasPoolingOrEmbeddingFiles: Bool = false
    var hasExplicitMoEConfig: Bool = false
    var hasDenseTextConfig: Bool = false
    var expertCount: Int? = nil
    var activeExpertCount: Int? = nil
    var hasChatTemplate: Bool = false
    var chatTemplateSupportsTools: Bool = false
    var chatTemplateSupportsThinking: Bool = false
}

// MARK: - Pure Classifier

enum LocalModelProfileClassifier {
    static func classify(_ signals: LocalModelClassificationSignals) -> LocalModelProfile {
        let nameCorpus = [signals.name, signals.repoID ?? ""].joined(separator: " ")
        let lowerName = nameCorpus.lowercased()
        let lowerPipeline = (signals.pipelineTag ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerTags = Set(signals.tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        let lowerArchs = ([signals.architecture ?? ""] + signals.architectures)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        let archJoined = lowerArchs.joined(separator: " ")
        let lowerFinetune = (signals.finetuneHint ?? "").lowercased()

        // MARK: Capabilities

        var capSet: Set<LocalModelCapability> = []

        // 1. Embedding / Rerank
        let embeddingPipelines: Set<String> = ["feature-extraction", "sentence-similarity", "text-ranking"]
        let embeddingTags: Set<String> = ["sentence-transformers", "embedding", "embeddings", "reranker", "feature-extraction", "text-ranking"]
        let embeddingArchMarkers = ["bert", "roberta", "nomic_bert", "nomic-bert", "jina_bert", "embedding", "rerank", "sequenceclassification"]
        let embeddingNameTokens = ["embed", "embedding", "embeddings", "rerank", "reranker", "bge", "gte", "e5", "nomic-embed", "mxbai-embed", "jina-embeddings"]
        let isEmbedding = embeddingPipelines.contains(lowerPipeline)
            || signals.hasPoolingOrEmbeddingFiles
            || !lowerTags.intersection(embeddingTags).isEmpty
            || embeddingArchMarkers.contains { archJoined.contains($0) }
            || containsAnyToken(embeddingNameTokens, in: lowerName)
        if isEmbedding {
            capSet.insert(.embedding)
        }

        // 2. Image Generation
        let imageGenPipelines: Set<String> = ["text-to-image", "image-to-image"]
        let imageGenTags: Set<String> = ["diffusers", "text-to-image", "image-to-image", "stable-diffusion"]
        let imageGenNameMarkers = ["flux", "sdxl", "sd3", "stable-diffusion", "z-image", "qwen-image", "hidream", "hunyuan-dit", "kolors"]
        let isImageGen = imageGenPipelines.contains(lowerPipeline)
            || !lowerTags.intersection(imageGenTags).isEmpty
            || (lowerPipeline != "text-generation" && containsAnyToken(imageGenNameMarkers, in: lowerName))
        if isImageGen {
            capSet.insert(.imageGeneration)
        }

        // 3. Audio (ASR / TTS / Audio-LLM / Omni)
        let audioPipelines: Set<String> = [
            "automatic-speech-recognition",
            "text-to-speech",
            "audio-to-audio",
            "audio-classification",
            "audio-text-to-text",
            "any-to-any",
        ]
        let audioTags: Set<String> = [
            "audio", "speech", "asr", "tts", "whisper", "mlx-audio", "omni",
            "automatic-speech-recognition", "text-to-speech",
        ]
        let audioArchMarkers = [
            "whisper", "wav2vec", "hubert", "qwen2_audio", "qwen2_5_omni", "qwen3_omni",
            "minicpmo", "voxtral", "ultravox", "kokoro", "parakeet", "sensevoice",
            "cosyvoice", "bark", "f5_tts", "orpheus", "csm",
        ]
        let audioNameSubstrings = [
            "whisper", "kokoro", "cosyvoice", "sensevoice", "funasr", "parakeet",
            "f5-tts", "orpheus", "chatterbox", "bark", "voxtral", "ultravox",
            "qwen2-audio", "qwen2.5-omni", "qwen3-omni", "minicpm-o", "fish-speech",
            "spark-tts", "index-tts", "megatts", "marvis", "kitten-tts", "moonshine", "sesame-csm",
        ]
        let audioDelimitedTokens = ["asr", "tts", "stt", "speech", "audio", "omni"]
        let isAudio = signals.hasAudioConfig
            || audioPipelines.contains(lowerPipeline)
            || !lowerTags.intersection(audioTags).isEmpty
            || audioArchMarkers.contains { archJoined.contains($0) }
            || audioNameSubstrings.contains { lowerName.contains($0) }
            || containsAnyToken(audioDelimitedTokens, in: lowerName)
        if isAudio {
            capSet.insert(.audio)
        }

        // Pure ASR/TTS specialists vs Audio-LLM / Omni
        let omniOrAudioLLMSubstrings = ["qwen2-audio", "voxtral", "ultravox", "minicpm-o", "qwen2.5-omni", "qwen3-omni"]
        let pureAudioOnlyMarkers = [
            "whisper", "kokoro", "cosyvoice", "sensevoice", "funasr", "parakeet",
            "f5-tts", "orpheus", "chatterbox", "bark", "fish-speech", "moonshine",
            "spark-tts", "index-tts", "megatts", "marvis", "kitten-tts", "sesame-csm",
        ]
        let isOmniOrAudioLLM = lowerPipeline == "audio-text-to-text"
            || lowerPipeline == "any-to-any"
            || lowerTags.contains("omni")
            || containsAnyToken(["omni"], in: lowerName)
            || omniOrAudioLLMSubstrings.contains { lowerName.contains($0) }
            || ["qwen2_audio", "qwen2_5_omni", "qwen3_omni", "minicpmo", "voxtral", "ultravox"].contains { archJoined.contains($0) }
        let isPureAudioSpecialist = isAudio && !isOmniOrAudioLLM && (
            lowerPipeline == "automatic-speech-recognition"
            || lowerPipeline == "text-to-speech"
            || lowerPipeline == "audio-to-audio"
            || lowerPipeline == "audio-classification"
            || pureAudioOnlyMarkers.contains { lowerName.contains($0) }
            || ["whisper", "wav2vec", "hubert", "kokoro", "parakeet", "sensevoice", "cosyvoice", "bark", "f5_tts", "orpheus", "csm"].contains { archJoined.contains($0) }
        )

        // 4. Vision (VL / VLM / Multimodal)
        let visionPipelines: Set<String> = [
            "image-text-to-text", "image-to-text", "visual-question-answering",
            "document-question-answering", "video-text-to-text", "any-to-any", "multi-modal",
        ]
        let visionTags: Set<String> = [
            "image-text-to-text", "image-to-text", "vision", "vlm",
            "multimodal", "multi-modal", "mlx-vlm", "ocr",
        ]
        let visionArchMarkers = [
            "vl", "vlm", "llava", "vision", "pixtral", "internvl", "minicpmv", "minicpmo",
            "paligemma", "mllama", "idefics", "molmo", "florence", "moondream", "smolvlm",
            "cogvlm", "janus", "omni",
        ]
        let visionNameSubstrings = [
            "-vl", "_vl", "llava", "pixtral", "internvl", "minicpm-v", "minicpm-o", "minicpmv",
            "moondream", "smolvlm", "paligemma", "florence", "molmo", "idefics", "cogvlm",
            "janus", "qvq", "kimi-vl", "glm-4v", "glm-4.1v", "glm-4.5v", "llama-4",
        ]
        let visionDelimitedTokens = ["vl", "vlm", "vision", "ocr", "omni"]

        // Exclude gemma3_text from architecture vision detection
        let filteredArchJoined = archJoined.replacingOccurrences(of: "gemma3_text", with: "")
        let archHasVision = visionArchMarkers.contains { marker in
            if marker == "vl" {
                return filteredArchJoined.contains("qwen2_vl")
                    || filteredArchJoined.contains("qwen2vl")
                    || filteredArchJoined.contains("qwen2_5_vl")
                    || filteredArchJoined.contains("qwen3_vl")
                    || filteredArchJoined.contains("vl")
                    && !filteredArchJoined.contains("gemma3_text")
            }
            return filteredArchJoined.contains(marker)
        }

        let explicitLocalVision = signals.hasVisionConfig || signals.hasMMProj
        let inferredVision = !signals.isLocalGGUFWithoutMMProj && (
            visionPipelines.contains(lowerPipeline)
            || !lowerTags.intersection(visionTags).isEmpty
            || archHasVision
            || visionNameSubstrings.contains { lowerName.contains($0) }
            || containsAnyToken(visionDelimitedTokens, in: lowerName)
        )
        if explicitLocalVision || inferredVision {
            capSet.insert(.vision)
        }

        // 5. Text generation / chat
        let generativeTextPipelines: Set<String> = [
            "text-generation", "text2text-generation", "conversational",
            "image-text-to-text", "audio-text-to-text", "video-text-to-text", "any-to-any",
        ]
        if generativeTextPipelines.contains(lowerPipeline) || (!isEmbedding && !isImageGen && !isPureAudioSpecialist) {
            capSet.insert(.text)
        }

        // 6. Reasoning / Thinking
        let reasoningTags: Set<String> = ["reasoning", "thinking", "chain-of-thought"]
        let reasoningSubstrings = [
            "deepseek-r1", "r1-distill", "-r1", "qwq", "qvq", "thinking", "reasoner",
            "reasoning", "sky-t1", "marco-o1", "openthinker", "magistral", "glm-z1",
            "hunyuan-t1", "seed-thinking", "gpt-oss",
        ]
        let isQwen3 = lowerName.contains("qwen3") || archJoined.contains("qwen3")
        let qwen3RemoteReasoning = isQwen3
            && !signals.hasChatTemplate
            && !isEmbedding
            && !lowerName.contains("coder")
            && !lowerName.contains("instruct-2507")
        if signals.chatTemplateSupportsThinking
            || !lowerTags.intersection(reasoningTags).isEmpty
            || reasoningSubstrings.contains(where: { lowerName.contains($0) })
            || qwen3RemoteReasoning {
            capSet.insert(.reasoning)
        }

        // 7. Tools / Function calling
        let toolTags: Set<String> = ["tool-use", "tool-calling", "function-calling", "tools"]
        let toolSubstrings = ["function-calling", "tool-use", "hermes", "watt-tool"]
        if signals.chatTemplateSupportsTools
            || !lowerTags.intersection(toolTags).isEmpty
            || toolSubstrings.contains(where: { lowerName.contains($0) }) {
            capSet.insert(.tools)
        }

        // 8. Code
        let codeTags: Set<String> = ["code", "coding", "code-generation"]
        let codeSubstrings = [
            "coder", "codestral", "devstral", "starcoder", "codellama",
            "codegeex", "codeqwen", "opencoder", "granite-code", "swe-",
        ]
        if !lowerTags.intersection(codeTags).isEmpty
            || codeSubstrings.contains(where: { lowerName.contains($0) }) {
            capSet.insert(.code)
        }

        // Canonical ordering
        let capabilities = LocalModelCapability.allCases.filter { capSet.contains($0) }

        // MARK: Density (Dense vs MoE)

        let activeParam = extractActiveParameterSize(from: nameCorpus)
        let moeArchMarkers = [
            "moe", "mixtral", "deepseek_v2", "deepseek_v3", "deepseek2", "qwen2_moe",
            "qwen3_moe", "qwen2moe", "qwen3moe", "qwen3_vl_moe", "minicpm5_moe",
            "glm4_moe", "glm4moe", "llama4", "phimoe", "olmoe", "dbrx", "arctic",
            "jamba", "granitemoe", "bailing_moe", "ernie4_5_moe", "gpt_oss",
            "dots1", "hunyuan_v1_moe", "lfm2_moe",
        ]
        let moeTags: Set<String> = ["moe", "mixture-of-experts", "mixtral"]
        let isDistill = lowerName.contains("distill") || lowerTags.contains("distill")
        let hasDeepSeekMoEName = !isDistill && (
            lowerName.contains("deepseek-v2")
            || lowerName.contains("deepseek-v3")
            || lowerName.contains("deepseek-r1")
        )
        let hasExpertPattern = matchesRegex(#"(?i)\b\d+x\d+(?:\.\d+)?b\b"#, in: lowerName)
            || matchesRegex(#"(?i)\b\d+(?:\.\d+)?b-\d+e\b"#, in: lowerName)

        let isMoE = signals.hasExplicitMoEConfig
            || (signals.expertCount ?? 0) > 1
            || (signals.activeExpertCount ?? 0) > 0
            || activeParam != nil
            || moeArchMarkers.contains { archJoined.contains($0) }
            || !lowerTags.intersection(moeTags).isEmpty
            || hasExpertPattern
            || containsAnyToken(["moe", "mixtral", "gpt-oss"], in: lowerName)
            || hasDeepSeekMoEName

        let knownDenseArchMarkers = [
            "qwen2", "qwen3", "llama", "mistral", "gemma", "gemma2", "gemma3", "gemma3_text",
            "phi", "phi3", "phi4", "minicpm", "minicpm3", "minicpmv", "glm", "glm4", "chatglm",
            "internlm2", "internlm3", "yi", "baichuan", "smollm3", "olmo2",
            "qwen2_vl", "qwen2_5_vl", "qwen3_vl", "llava", "pixtral", "paligemma",
            "mllama", "starcoder2", "granite", "exaone", "cohere",
        ]
        let isDense = !isMoE && !isImageGen && (
            signals.hasDenseTextConfig
            || knownDenseArchMarkers.contains { marker in
                lowerArchs.contains { $0 == marker || $0.hasPrefix(marker + "for") }
            }
            || lowerName.contains("distill")
            || containsAnyToken(["dense"], in: lowerName)
        )

        let density: LocalModelDensity = isMoE ? .moe : (isDense ? .dense : .unknown)

        // MARK: Traits

        var traits: [LocalModelTrait] = []
        let hasInstructName = containsAnyToken(["instruct", "chat", "it", "thinking", "coder", "qwq", "r1"], in: lowerName)
            || lowerName.contains("-it")
            || lowerName.contains("_it")
        let isBase = (lowerFinetune.contains("base") || lowerFinetune.contains("pretrain"))
            || (!hasInstructName && (
                containsAnyToken(["base", "pt"], in: lowerName)
                || lowerName.contains("-pt")
                || lowerName.contains("_pt")
            ))
        let isInstruct = !isBase && (
            lowerFinetune.contains("instruct")
            || lowerFinetune.contains("chat")
            || lowerTags.contains("conversational")
            || signals.hasChatTemplate
            || hasInstructName
        )
        let isUncensored = lowerName.contains("uncensored")
            || lowerName.contains("abliterated")
            || lowerName.contains("heretic")
            || lowerTags.contains("uncensored")
            || lowerTags.contains("abliterated")

        if isInstruct { traits.append(.instruct) }
        if isBase { traits.append(.base) }
        if isDistill { traits.append(.distill) }
        if isUncensored { traits.append(.uncensored) }

        return LocalModelProfile(
            capabilities: capabilities,
            density: density,
            activeParameterSize: activeParam,
            expertCount: signals.expertCount,
            activeExpertCount: signals.activeExpertCount,
            traits: traits
        )
    }

    static func extractActiveParameterSize(from text: String) -> String? {
        let pattern = #"(?i)(?:^|[-_\s/])(A\d+(?:\.\d+)?B)(?:[-_\s/.]|$)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let nsRange = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: nsRange),
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range]).uppercased()
    }

    private static func containsAnyToken(_ tokens: [String], in lowerText: String) -> Bool {
        let parts = lowerText
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
        let partSet = Set(parts)
        for token in tokens {
            if token.contains("-") || token.contains("_") || token.contains(".") {
                if lowerText.contains(token) { return true }
            } else if partSet.contains(token) {
                return true
            }
        }
        return false
    }

    private static func matchesRegex(_ pattern: String, in text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }
}

// MARK: - Quantization Quality Guide & Context Formatting

enum LocalQuantizationGuide {
    struct Info: Equatable, Sendable {
        let tierTitle: String
        let summary: String
        let isRecommendedBalance: Bool
        let qualityRank: Int
    }

    static func info(for rawQuantOrLabel: String?) -> Info? {
        guard let raw = rawQuantOrLabel?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        let upper = raw.uppercased()

        if upper.contains("BF16") || upper.contains("FP16") || upper.contains("F16") || upper.contains("16-BIT") || upper.contains("16BIT") {
            return Info(
                tierTitle: L("原精度"),
                summary: L("几乎无损，但体积与内存占用最大，适合内存非常充裕时使用"),
                isRecommendedBalance: false,
                qualityRank: 70
            )
        }
        if upper.contains("Q8_") || upper.contains("FP8") || upper.contains("8-BIT") || upper.contains("8BIT") {
            return Info(
                tierTitle: L("高保真"),
                summary: L("质量非常接近原精度，适合内存宽裕且追求细节时使用"),
                isRecommendedBalance: false,
                qualityRank: 60
            )
        }
        if upper.contains("Q6_") || upper.contains("6-BIT") || upper.contains("6BIT") {
            return Info(
                tierTitle: L("高质量"),
                summary: L("质量损失极小，体积比 Q8 更省，适合中大内存机型"),
                isRecommendedBalance: false,
                qualityRank: 50
            )
        }
        if upper.contains("Q5_") || upper.contains("5-BIT") || upper.contains("5BIT") {
            return Info(
                tierTitle: L("均衡偏高"),
                summary: L("质量略高于 Q4，体积适度增加"),
                isRecommendedBalance: false,
                qualityRank: 45
            )
        }
        if upper.contains("Q4_") || upper.contains("IQ4_") || upper.contains("4-BIT") || upper.contains("4BIT") {
            return Info(
                tierTitle: L("推荐均衡"),
                summary: L("画质/精度与体积、速度的最佳平衡点，新手首选"),
                isRecommendedBalance: true,
                qualityRank: 40
            )
        }
        if upper.contains("Q3_") || upper.contains("IQ3_") || upper.contains("3-BIT") || upper.contains("3BIT") {
            return Info(
                tierTitle: L("紧凑压缩"),
                summary: L("明显压缩体积以塞进更小内存，回答质量会有所下降"),
                isRecommendedBalance: false,
                qualityRank: 25
            )
        }
        if upper.contains("Q2_") || upper.contains("IQ2_") || upper.contains("IQ1_") || upper.contains("2-BIT") || upper.contains("2BIT") {
            return Info(
                tierTitle: L("极限压缩"),
                summary: L("体积最小但精度损失明显，容易胡言乱语，仅作内存受限时兜底"),
                isRecommendedBalance: false,
                qualityRank: 10
            )
        }
        return nil
    }

    static func recommendedVariantID(in variants: [LocalRemoteVariant]) -> String? {
        guard !variants.isEmpty else { return nil }
        let fitting = variants.filter { !$0.memoryFit.isExceeds }
        guard !fitting.isEmpty else { return nil }

        let comfortable = fitting.filter {
            if case .comfortable = $0.memoryFit { return true }
            return false
        }
        let pool = comfortable.isEmpty ? fitting : comfortable

        func preferenceScore(_ v: LocalRemoteVariant) -> Int {
            let q = (v.quantization ?? v.label).uppercased()
            if q.contains("Q4_K_M") { return 100 }
            if q.contains("4-BIT") || q.contains("4BIT") { return 96 }
            if q.contains("IQ4_NL") { return 92 }
            if q.contains("IQ4_XS") { return 90 }
            if q.contains("Q4_") { return 85 }
            if q.contains("Q5_K_M") { return 80 }
            if q.contains("Q6_K") { return 75 }
            if q.contains("Q8_0") || q.contains("8-BIT") || q.contains("8BIT") { return 70 }
            if let info = info(for: q) { return info.qualityRank }
            return 30
        }

        return pool.max { a, b in
            let sa = preferenceScore(a)
            let sb = preferenceScore(b)
            if sa != sb { return sa < sb }
            return a.sizeBytes < b.sizeBytes
        }?.id
    }

    static func formatContextLength(_ ctx: Int) -> String {
        guard ctx > 0 else { return "0" }
        if ctx >= 1024 && ctx % 1024 == 0 {
            return "\(ctx / 1024)K"
        }
        if ctx >= 1000 && ctx % 1000 == 0 {
            return "\(ctx / 1000)K"
        }
        if ctx >= 1024 {
            let k = Double(ctx) / 1024.0
            if abs(k.rounded() - k) < 0.05 {
                return "\(Int(k.rounded()))K"
            }
            return String(format: "%.1fK", k)
        }
        return "\(ctx)"
    }
}
