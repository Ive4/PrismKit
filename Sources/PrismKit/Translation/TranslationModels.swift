// SPDX-License-Identifier: MIT

import Foundation

/// 翻译支持的语种。
enum TranslationLanguage: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto = "auto"
    case zhCN = "zh-CN"
    case zhTW = "zh-TW"
    case en = "en"
    case ja = "ja"
    case ko = "ko"
    case fr = "fr"
    case de = "de"
    case es = "es"
    case ru = "ru"

    var id: String { rawValue }

    /// 可作为目标语言的列表（不包含自动检测）。
    static let targetLanguages: [TranslationLanguage] = allCases.filter { $0 != .auto }

    var title: String {
        switch self {
        case .auto: L("自动检测")
        case .zhCN: L("简体中文")
        case .zhTW: L("繁体中文")
        case .en: L("英语")
        case .ja: L("日语")
        case .ko: L("韩语")
        case .fr: L("法语")
        case .de: L("德语")
        case .es: L("西班牙语")
        case .ru: L("俄语")
        }
    }

    var shortLabel: String {
        switch self {
        case .auto: L("自动")
        case .zhCN: L("简中")
        case .zhTW: L("繁")
        case .en: "EN"
        case .ja: "JA"
        case .ko: "KO"
        case .fr: "FR"
        case .de: "DE"
        case .es: "ES"
        case .ru: "RU"
        }
    }

    /// Google Translate 语种代码。
    var googleCode: String { rawValue }

    /// Bing / Microsoft Translator 语种代码。
    var bingCode: String {
        switch self {
        case .auto: ""
        case .zhCN: "zh-Hans"
        case .zhTW: "zh-Hant"
        case .en: "en"
        case .ja: "ja"
        case .ko: "ko"
        case .fr: "fr"
        case .de: "de"
        case .es: "es"
        case .ru: "ru"
        }
    }

    /// DeepL 目标语种代码。
    var deepLTargetCode: String {
        switch self {
        case .auto, .zhCN: "ZH-HANS"
        case .zhTW: "ZH-HANT"
        case .en: "EN-US"
        case .ja: "JA"
        case .ko: "KO"
        case .fr: "FR"
        case .de: "DE"
        case .es: "ES"
        case .ru: "RU"
        }
    }

    /// DeepL 源语种代码（nil 表示自动检测）。
    var deepLSourceCode: String? {
        switch self {
        case .auto: nil
        case .zhCN, .zhTW: "ZH"
        case .en: "EN"
        case .ja: "JA"
        case .ko: "KO"
        case .fr: "FR"
        case .de: "DE"
        case .es: "ES"
        case .ru: "RU"
        }
    }

    /// 百度翻译语种代码。
    var baiduCode: String {
        switch self {
        case .auto: "auto"
        case .zhCN: "zh"
        case .zhTW: "cht"
        case .en: "en"
        case .ja: "jp"
        case .ko: "kor"
        case .fr: "fra"
        case .de: "de"
        case .es: "spa"
        case .ru: "ru"
        }
    }

    /// 腾讯云 TMT 语种代码。
    var tencentCode: String {
        switch self {
        case .auto: "auto"
        case .zhCN: "zh"
        case .zhTW: "zh-TW"
        case .en: "en"
        case .ja: "ja"
        case .ko: "ko"
        case .fr: "fr"
        case .de: "de"
        case .es: "es"
        case .ru: "ru"
        }
    }

    /// 有道智云语种代码。
    var youdaoCode: String {
        switch self {
        case .auto: "auto"
        case .zhCN: "zh-CHS"
        case .zhTW: "zh-CHT"
        case .en: "en"
        case .ja: "ja"
        case .ko: "ko"
        case .fr: "fr"
        case .de: "de"
        case .es: "es"
        case .ru: "ru"
        }
    }

    /// 阿里云机器翻译语种代码。
    var aliyunCode: String {
        switch self {
        case .auto: "auto"
        case .zhCN: "zh"
        case .zhTW: "zh-tw"
        case .en: "en"
        case .ja: "ja"
        case .ko: "ko"
        case .fr: "fr"
        case .de: "de"
        case .es: "es"
        case .ru: "ru"
        }
    }

    /// 彩云小译语种代码（仅支持中/英/日，其他返回 nil）。
    var caiyunCode: String? {
        switch self {
        case .auto: "auto"
        case .zhCN: "zh"
        case .en: "en"
        case .ja: "ja"
        case .zhTW, .ko, .fr, .de, .es, .ru: nil
        }
    }

    /// 给大模型提示词用的英文语言名。
    var promptName: String {
        switch self {
        case .auto: "Auto"
        case .zhCN: "Simplified Chinese"
        case .zhTW: "Traditional Chinese"
        case .en: "English"
        case .ja: "Japanese"
        case .ko: "Korean"
        case .fr: "French"
        case .de: "German"
        case .es: "Spanish"
        case .ru: "Russian"
        }
    }

    /// 语音朗读使用的 BCP-47 语种代码。
    var speechLocale: String {
        switch self {
        case .auto, .en: "en-US"
        case .zhCN: "zh-CN"
        case .zhTW: "zh-TW"
        case .ja: "ja-JP"
        case .ko: "ko-KR"
        case .fr: "fr-FR"
        case .de: "de-DE"
        case .es: "es-ES"
        case .ru: "ru-RU"
        }
    }

    /// 从常见别名或接口返回的语种代码解析（具体别名表见 TranslationQueryParser.swift）。
    static func parseAlias(_ raw: String) -> TranslationLanguage? {
        TranslationLanguageAliases.parse(raw)
    }

    /// 当目标语种未显式指定时，根据输入文字脚本自动推断最自然的目标语种。
    /// 例如默认目标为简体中文、次要目标为英语：输入英文/日文等 -> 简体中文；输入中文 -> 英语。
    static func resolveTarget(
        for text: String,
        preferred: TranslationLanguage,
        secondary: TranslationLanguage
    ) -> TranslationLanguage {
        let primaryTarget = preferred == .auto ? .zhCN : preferred
        let fallbackTarget = secondary == .auto ? .en : secondary
        let dominant = detectScriptLanguage(in: text)
        if dominant == primaryTarget || (dominant == .zhCN && primaryTarget == .zhTW) || (dominant == .zhTW && primaryTarget == .zhCN) {
            return fallbackTarget == primaryTarget ? (primaryTarget == .en ? .zhCN : .en) : fallbackTarget
        }
        return primaryTarget
    }

    /// 轻量脚本启发式判断，主要用于决定中英互译方向（无外部依赖、微秒级）。
    static func detectScriptLanguage(in text: String) -> TranslationLanguage? {
        var cjk = 0
        var kana = 0
        var hangul = 0
        var cyrillic = 0
        var latin = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x3040...0x309F).contains(v) || (0x30A0...0x30FF).contains(v) {
                kana += 1
            } else if (0xAC00...0xD7AF).contains(v) || (0x1100...0x11FF).contains(v) {
                hangul += 1
            } else if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) {
                cjk += 1
            } else if (0x0400...0x04FF).contains(v) {
                cyrillic += 1
            } else if (0x0041...0x005A).contains(v) || (0x0061...0x007A).contains(v) {
                latin += 1
            }
        }
        if kana > 0 && kana * 3 >= cjk { return .ja }
        if hangul > 0 && hangul >= cjk { return .ko }
        if cjk > 0 && cjk * 2 >= latin { return .zhCN }
        if cyrillic > 0 && cyrillic >= latin { return .ru }
        if latin > 0 { return .en }
        return nil
    }
}

/// 翻译引擎类型。
enum TranslationProviderKind: String, Codable, CaseIterable, Identifiable, Sendable {
    /// 内置免 Key（必应网页优先，自动回退 Google 与 MyMemory）
    case builtIn
    /// 微软必应网页翻译（免 Key）
    case bing
    /// Google 翻译（免 Key 多节点）
    case google
    /// 百度翻译开放平台
    case baidu
    /// 腾讯云机器翻译 TMT
    case tencent
    /// 有道智云文本翻译
    case youdao
    /// 阿里云机器翻译
    case aliyun
    /// 彩云小译
    case caiyun
    /// DeepL API（支持自定义代理 / DeepLX）
    case deepL
    /// OpenAI 兼容接口（支持 OpenAI / DeepSeek / 硅基流动 / Ollama 等）
    case openAI

    static let freeProviders: [TranslationProviderKind] = [.builtIn, .bing, .google]
    static let apiProviders: [TranslationProviderKind] = [.baidu, .tencent, .youdao, .aliyun, .caiyun, .deepL, .openAI]

    var id: String { rawValue }

    var title: String {
        switch self {
        case .builtIn: L("内置翻译（免配置）")
        case .bing: L("必应翻译（免配置）")
        case .google: L("Google 翻译（免配置）")
        case .baidu: L("百度翻译 API")
        case .tencent: L("腾讯翻译 API")
        case .youdao: L("有道翻译 API")
        case .aliyun: L("阿里翻译 API")
        case .caiyun: L("彩云小译 API")
        case .deepL: L("DeepL API")
        case .openAI: L("OpenAI 兼容模型")
        }
    }

    var shortTitle: String {
        switch self {
        case .builtIn: L("内置翻译")
        case .bing: L("必应")
        case .google: "Google"
        case .baidu: L("百度")
        case .tencent: L("腾讯")
        case .youdao: L("有道")
        case .aliyun: L("阿里")
        case .caiyun: L("彩云")
        case .deepL: "DeepL"
        case .openAI: "LLM"
        }
    }

    var requiresCredentials: Bool {
        switch self {
        case .builtIn, .bing, .google: false
        case .baidu, .tencent, .youdao, .aliyun, .caiyun, .deepL, .openAI: true
        }
    }

    var consoleURL: URL? {
        switch self {
        case .builtIn, .bing, .google: nil
        case .baidu: URL(string: "https://fanyi-api.baidu.com/")
        case .tencent: URL(string: "https://console.cloud.tencent.com/tmt")
        case .youdao: URL(string: "https://ai.youdao.com/")
        case .aliyun: URL(string: "https://www.aliyun.com/product/ai/base_alimt")
        case .caiyun: URL(string: "https://dashboard.caiyunapp.com/")
        case .deepL: URL(string: "https://www.deepl.com/pro-api")
        case .openAI: nil
        }
    }

    var setupHint: String {
        switch self {
        case .builtIn:
            L("免配置多源自动切换（必应优先，自动回退 Google 与 MyMemory）")
        case .bing:
            L("免配置使用必应网页接口，支持自动语种检测与拼音/音标")
        case .google:
            L("免配置多节点 Google 翻译接口（网络受限时自动切换镜像节点）")
        case .baidu:
            L("使用百度翻译开放平台通用接口，个人标准版每月有免费字符额度")
        case .tencent:
            L("使用腾讯云机器翻译（TMT），每月提供 500 万免费字符额度")
        case .youdao:
            L("使用有道智云 v3 翻译接口，单词可同时返回音标与简明词典释义")
        case .aliyun:
            L("使用阿里云机器翻译通用版，需填写具有 Alimt 权限的 AccessKey")
        case .caiyun:
            L("使用彩云小译开放接口，擅长中、英、日互译")
        case .deepL:
            L("支持官方 DeepL 免费/Pro 接口，也可填写 DeepLX 等兼容代理地址")
        case .openAI:
            L("支持 OpenAI、DeepSeek、硅基流动及本机 llama.cpp / MLX 本地网关等兼容接口")
        }
    }

    var maxConcurrentBlocks: Int {
        switch self {
        case .baidu: 1
        case .youdao, .caiyun: 2
        case .builtIn, .bing, .google, .tencent, .aliyun, .deepL, .openAI: 3
        }
    }

    func isConfigured(in config: TranslationConfig) -> Bool {
        switch self {
        case .builtIn, .bing, .google:
            return true
        case .baidu:
            return !config.baiduAppID.trimmedValue.isEmpty && !config.baiduSecretKey.trimmedValue.isEmpty
        case .tencent:
            return !config.tencentSecretId.trimmedValue.isEmpty && !config.tencentSecretKey.trimmedValue.isEmpty
        case .youdao:
            return !config.youdaoAppKey.trimmedValue.isEmpty && !config.youdaoAppSecret.trimmedValue.isEmpty
        case .aliyun:
            return !config.aliyunAccessKeyId.trimmedValue.isEmpty && !config.aliyunAccessKeySecret.trimmedValue.isEmpty
        case .caiyun:
            return !config.caiyunToken.trimmedValue.isEmpty
        case .deepL:
            let custom = config.deepLCustomURL.trimmedValue
            if !custom.isEmpty {
                return true
            }
            return !config.deepLAPIKey.trimmedValue.isEmpty
        case .openAI:
            let base = config.openAIBaseURL.trimmedValue
            let isLocal = base.contains("localhost") || base.contains("127.0.0.1")
            return isLocal || !config.openAIAPIKey.trimmedValue.isEmpty
        }
    }
}

/// 腾讯云机器翻译可用地域。
enum TencentTranslationRegion: String, CaseIterable, Identifiable, Sendable {
    case beijing = "ap-beijing"
    case shanghai = "ap-shanghai"
    case guangzhou = "ap-guangzhou"
    case chengdu = "ap-chengdu"
    case hongkong = "ap-hongkong"
    case singapore = "ap-singapore"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .beijing: L("华北（北京 ap-beijing）")
        case .shanghai: L("华东（上海 ap-shanghai）")
        case .guangzhou: L("华南（广州 ap-guangzhou）")
        case .chengdu: L("西南（成都 ap-chengdu）")
        case .hongkong: L("中国香港（ap-hongkong）")
        case .singapore: L("新加坡（ap-singapore）")
        }
    }
}

/// 翻译模块持久化配置。
struct TranslationConfig: Codable, Equatable {
    /// 启用翻译功能
    var enabled = true
    /// 在文件搜索框内输入 `fy ` / `翻译 ` 快速内联翻译
    var searchPrefixEnabled = true
    /// 选中文字后右键显示快速翻译（含系统右键服务与右键浮钮）
    var contextMenuEnabled = true
    /// 翻译服务引擎
    var provider: TranslationProviderKind = .builtIn
    /// 默认目标语种（输入外语时译为此语种）
    var defaultTargetLanguage: TranslationLanguage = .zhCN
    /// 次要目标语种（输入默认目标语种文本时反向译为此语种）
    var secondaryTargetLanguage: TranslationLanguage = .en
    /// 全局打开独立翻译面板快捷键
    var openShortcut: WinShortcut?
    /// 全局划词翻译快捷键（自动复制当前选中文本并翻译）
    var selectionShortcut: WinShortcut?
    /// 全局截图翻译快捷键（框选区域识别文字并生成译文贴图）
    var captureShortcut: WinShortcut?
    /// 百度翻译 APP ID 与密钥
    var baiduAppID = ""
    var baiduSecretKey = ""
    /// 腾讯云 TMT 密钥与地域
    var tencentSecretId = ""
    var tencentSecretKey = ""
    var tencentRegion = TencentTranslationRegion.beijing.rawValue
    /// 有道智云应用 ID 与密钥
    var youdaoAppKey = ""
    var youdaoAppSecret = ""
    /// 阿里云机器翻译 AccessKey
    var aliyunAccessKeyId = ""
    var aliyunAccessKeySecret = ""
    /// 彩云小译 Token
    var caiyunToken = ""
    /// OpenAI 兼容接口地址
    var openAIBaseURL = "https://api.openai.com/v1"
    /// OpenAI 兼容模型名称
    var openAIModel = "gpt-4o-mini"
    /// OpenAI 兼容 API Key
    var openAIAPIKey = ""
    /// DeepL API Key
    var deepLAPIKey = ""
    /// DeepL 使用免费版端点（api-free.deepl.com）
    var deepLUseFreeAPI = true
    /// DeepL 自定义接口地址（如 DeepLX / 自建代理）
    var deepLCustomURL = ""

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = TranslationConfig()
        enabled = c.value(.enabled, default: d.enabled)
        searchPrefixEnabled = c.value(.searchPrefixEnabled, default: d.searchPrefixEnabled)
        contextMenuEnabled = c.value(.contextMenuEnabled, default: d.contextMenuEnabled)
        provider = c.value(.provider, default: d.provider)
        let primary = c.value(.defaultTargetLanguage, default: d.defaultTargetLanguage)
        defaultTargetLanguage = primary == .auto ? .zhCN : primary
        let secondary = c.value(.secondaryTargetLanguage, default: d.secondaryTargetLanguage)
        secondaryTargetLanguage = secondary == .auto ? .en : secondary
        openShortcut = try? c.decodeIfPresent(WinShortcut.self, forKey: .openShortcut)
        selectionShortcut = try? c.decodeIfPresent(WinShortcut.self, forKey: .selectionShortcut)
        captureShortcut = try? c.decodeIfPresent(WinShortcut.self, forKey: .captureShortcut)
        baiduAppID = c.value(.baiduAppID, default: d.baiduAppID)
        baiduSecretKey = c.value(.baiduSecretKey, default: d.baiduSecretKey)
        tencentSecretId = c.value(.tencentSecretId, default: d.tencentSecretId)
        tencentSecretKey = c.value(.tencentSecretKey, default: d.tencentSecretKey)
        tencentRegion = c.value(.tencentRegion, default: d.tencentRegion)
        youdaoAppKey = c.value(.youdaoAppKey, default: d.youdaoAppKey)
        youdaoAppSecret = c.value(.youdaoAppSecret, default: d.youdaoAppSecret)
        aliyunAccessKeyId = c.value(.aliyunAccessKeyId, default: d.aliyunAccessKeyId)
        aliyunAccessKeySecret = c.value(.aliyunAccessKeySecret, default: d.aliyunAccessKeySecret)
        caiyunToken = c.value(.caiyunToken, default: d.caiyunToken)
        openAIBaseURL = c.value(.openAIBaseURL, default: d.openAIBaseURL)
        openAIModel = c.value(.openAIModel, default: d.openAIModel)
        openAIAPIKey = c.value(.openAIAPIKey, default: d.openAIAPIKey)
        deepLAPIKey = c.value(.deepLAPIKey, default: d.deepLAPIKey)
        deepLUseFreeAPI = c.value(.deepLUseFreeAPI, default: d.deepLUseFreeAPI)
        deepLCustomURL = c.value(.deepLCustomURL, default: d.deepLCustomURL)
    }

    /// 区分同一引擎不同端点、模型或密钥的缓存指纹（修改密钥或端点后自动失效旧缓存）。
    var cacheFingerprint: String {
        switch provider {
        case .builtIn, .bing, .google:
            return ""
        case .baidu:
            return "\(baiduAppID.trimmedValue)|\(baiduSecretKey.trimmedValue.count)"
        case .tencent:
            return "\(tencentRegion.trimmedValue)|\(tencentSecretId.trimmedValue)|\(tencentSecretKey.trimmedValue.count)"
        case .youdao:
            return "\(youdaoAppKey.trimmedValue)|\(youdaoAppSecret.trimmedValue.count)"
        case .aliyun:
            return "\(aliyunAccessKeyId.trimmedValue)|\(aliyunAccessKeySecret.trimmedValue.count)"
        case .caiyun:
            return "\(caiyunToken.trimmedValue.hashValue)"
        case .deepL:
            return "\(deepLUseFreeAPI)|\(deepLCustomURL.trimmedValue)|\(deepLAPIKey.trimmedValue.count)"
        case .openAI:
            return "\(openAIBaseURL.trimmedValue)|\(openAIModel.trimmedValue)|\(openAIAPIKey.trimmedValue.count)"
        }
    }
}

private extension String {
    var trimmedValue: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// 简要词典释义（按词性分组）。
struct TranslationDictEntry: Equatable, Hashable, Sendable {
    let partOfSpeech: String
    let terms: [String]
}

/// 单次翻译结果。
struct TranslationResult: Equatable, Hashable, Sendable {
    let sourceText: String
    let translatedText: String
    let detectedSource: TranslationLanguage?
    let targetLanguage: TranslationLanguage
    let pronunciation: String?
    let dictionaryEntries: [TranslationDictEntry]
    let providerName: String

    var languageSummary: String {
        let from = detectedSource?.shortLabel ?? L("自动")
        return "\(from) → \(targetLanguage.shortLabel)"
    }
}

/// 搜索框 `fy` 快捷翻译解析结果。
enum TranslationQueryCommand: Equatable, Sendable {
    /// 仅输入了 `fy` / `翻译` 触发词，等待输入内容
    case prompt(target: TranslationLanguage?)
    /// 已输入待翻译正文
    case translate(text: String, source: TranslationLanguage, target: TranslationLanguage?)
}

/// 搜索框中展示的快捷翻译行状态。
struct QuickTranslationRowState: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case prompt
        case loading
        case ready(TranslationResult)
        case failed(String)
    }

    let id: String
    let sourceText: String
    let targetOverride: TranslationLanguage?
    let phase: Phase

    var translatedText: String? {
        if case .ready(let result) = phase { return result.translatedText }
        return nil
    }
}
