// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import PrismKit

@Suite("翻译模块")
struct TranslationTests {
    @Test func queryParserPromptAndBasicText() {
        #expect(TranslationQueryParser.parse("fy") == .prompt(target: nil))
        #expect(TranslationQueryParser.parse("  FY  ") == .prompt(target: nil))
        #expect(TranslationQueryParser.parse("翻译") == .prompt(target: nil))
        #expect(
            TranslationQueryParser.parse("fy hello world")
                == .translate(text: "hello world", source: .auto, target: nil)
        )
        #expect(
            TranslationQueryParser.parse("翻译 你好世界")
                == .translate(text: "你好世界", source: .auto, target: nil)
        )
        #expect(
            TranslationQueryParser.parse("fanyi prism kit")
                == .translate(text: "prism kit", source: .auto, target: nil)
        )
    }

    @Test func queryParserLanguageOverrides() {
        #expect(
            TranslationQueryParser.parse("fy->ja 你好")
                == .translate(text: "你好", source: .auto, target: .ja)
        )
        #expect(
            TranslationQueryParser.parse("fy:en 早上好")
                == .translate(text: "早上好", source: .auto, target: .en)
        )
        #expect(
            TranslationQueryParser.parse("fy/ko hello")
                == .translate(text: "hello", source: .auto, target: .ko)
        )
        #expect(
            TranslationQueryParser.parse("fy en->ja good morning")
                == .translate(text: "good morning", source: .en, target: .ja)
        )
        #expect(
            TranslationQueryParser.parse("fy->fr")
                == .prompt(target: .fr)
        )
    }

    @Test func queryParserDoesNotHijackFilenames() {
        #expect(TranslationQueryParser.parse("fy2025.xlsx") == nil)
        #expect(TranslationQueryParser.parse("fyc_report.pdf") == nil)
        #expect(TranslationQueryParser.parse("fy-report.docx") == nil)
        #expect(TranslationQueryParser.parse("translate.swift") == nil)
        #expect(TranslationQueryParser.parse("hello world") == nil)
    }

    @Test func smartTargetLanguageResolution() {
        #expect(
            TranslationLanguage.resolveTarget(for: "Hello world", preferred: .zhCN, secondary: .en) == .zhCN
        )
        #expect(
            TranslationLanguage.resolveTarget(for: "今天天气真好", preferred: .zhCN, secondary: .en) == .en
        )
        #expect(
            TranslationLanguage.resolveTarget(for: "こんにちは", preferred: .zhCN, secondary: .en) == .zhCN
        )
    }

    @Test func languageCodesAndAliases() {
        #expect(TranslationLanguage.parseAlias("zh-CHS") == .zhCN)
        #expect(TranslationLanguage.parseAlias("zh-CHT") == .zhTW)
        #expect(TranslationLanguage.parseAlias("cht") == .zhTW)
        #expect(TranslationLanguage.parseAlias("jp") == .ja)
        #expect(TranslationLanguage.parseAlias("kor") == .ko)
        #expect(TranslationLanguage.parseAlias("fra") == .fr)
        #expect(TranslationLanguage.parseAlias("spa") == .es)
        #expect(TranslationLanguage.parseAlias("zh-TW") == .zhTW)
        #expect(TranslationLanguage.parseAlias("zh-tw") == .zhTW)

        #expect(TranslationLanguage.zhTW.baiduCode == "cht")
        #expect(TranslationLanguage.ja.baiduCode == "jp")
        #expect(TranslationLanguage.zhTW.tencentCode == "zh-TW")
        #expect(TranslationLanguage.zhCN.youdaoCode == "zh-CHS")
        #expect(TranslationLanguage.zhTW.youdaoCode == "zh-CHT")
        #expect(TranslationLanguage.zhTW.aliyunCode == "zh-tw")
        #expect(TranslationLanguage.zhCN.caiyunCode == "zh")
        #expect(TranslationLanguage.fr.caiyunCode == nil)
    }

    @Test func configBackwardCompatibilityAndProvidersRoundTrip() throws {
        let emptyJSON = Data("{}".utf8)
        let decoded = try JSONDecoder().decode(AppConfig.self, from: emptyJSON)
        #expect(decoded.translation.enabled)
        #expect(decoded.translation.searchPrefixEnabled)
        #expect(decoded.translation.contextMenuEnabled)
        #expect(decoded.translation.provider == .builtIn)
        #expect(decoded.translation.tencentRegion == "ap-beijing")

        var custom = AppConfig()
        custom.translation.contextMenuEnabled = false
        custom.translation.searchPrefixEnabled = false
        custom.translation.provider = .tencent
        custom.translation.baiduAppID = "bd-app"
        custom.translation.baiduSecretKey = "bd-sec"
        custom.translation.tencentSecretId = "tx-id"
        custom.translation.tencentSecretKey = "tx-key"
        custom.translation.tencentRegion = "ap-shanghai"
        custom.translation.youdaoAppKey = "yd-key"
        custom.translation.youdaoAppSecret = "yd-sec"
        custom.translation.aliyunAccessKeyId = "ali-id"
        custom.translation.aliyunAccessKeySecret = "ali-sec"
        custom.translation.caiyunToken = "cy-tok"
        custom.translation.deepLCustomURL = "http://127.0.0.1:1188/translate"

        let data = try JSONEncoder().encode(custom)
        let roundTrip = try JSONDecoder().decode(AppConfig.self, from: data)
        #expect(roundTrip.translation == custom.translation)
        #expect(TranslationProviderKind.baidu.isConfigured(in: roundTrip.translation))
        #expect(TranslationProviderKind.tencent.isConfigured(in: roundTrip.translation))
        #expect(TranslationProviderKind.youdao.isConfigured(in: roundTrip.translation))
        #expect(TranslationProviderKind.aliyun.isConfigured(in: roundTrip.translation))
        #expect(TranslationProviderKind.caiyun.isConfigured(in: roundTrip.translation))
        #expect(TranslationProviderKind.deepL.isConfigured(in: roundTrip.translation))

        let blank = TranslationConfig()
        #expect(TranslationProviderKind.builtIn.isConfigured(in: blank))
        #expect(TranslationProviderKind.bing.isConfigured(in: blank))
        #expect(TranslationProviderKind.google.isConfigured(in: blank))
        #expect(!TranslationProviderKind.baidu.isConfigured(in: blank))
        #expect(!TranslationProviderKind.tencent.isConfigured(in: blank))
        #expect(!TranslationProviderKind.youdao.isConfigured(in: blank))
        #expect(!TranslationProviderKind.aliyun.isConfigured(in: blank))
        #expect(!TranslationProviderKind.caiyun.isConfigured(in: blank))
        #expect(!TranslationProviderKind.deepL.isConfigured(in: blank))
        #expect(!TranslationProviderKind.openAI.isConfigured(in: blank))

        var localLLM = blank
        localLLM.openAIBaseURL = "http://127.0.0.1:11434/v1"
        #expect(TranslationProviderKind.openAI.isConfigured(in: localLLM))
    }

    @Test func keyMapperTranslationShortcuts() {
        var kb = KeyboardConfig()
        kb.layout = .mac
        let mapper = KeyMapper(config: kb)
        let openShortcut = WinShortcut(keyCode: KeyCode.t, modifiers: [.ctrl, .shift])
        let selectionShortcut = WinShortcut(keyCode: KeyCode.d, modifiers: [.ctrl, .shift])
        var ctx = KeyContext(appKind: .normal, clipboardEnabled: true)
        ctx.translationEnabled = true
        ctx.translationOpenShortcut = openShortcut
        ctx.translationSelectionShortcut = selectionShortcut

        let flags = WinShortcut.flags(for: [.ctrl, .shift], layout: .mac)
        #expect(mapper.action(keyCode: KeyCode.t, flags: flags, context: ctx) == .command(.openTranslation))
        #expect(mapper.action(keyCode: KeyCode.d, flags: flags, context: ctx) == .command(.translateSelection))

        ctx.translationEnabled = false
        #expect(mapper.action(keyCode: KeyCode.t, flags: flags, context: ctx) == .pass)
    }

    @Test func cryptoRFC3986AndProviderSignatures() {
        // RFC 3986: spaces -> %20, Chinese -> UTF-8 percent encoding, unreserved untouched
        #expect(TranslationCrypto.rfc3986Encode("a-b_c.d~e +/你好") == "a-b_c.d~e%20%2B%2F%E4%BD%A0%E5%A5%BD")

        // Baidu official doc test vector
        #expect(
            TranslationCrypto.baiduSign(
                appID: "2015063000000001",
                query: "apple",
                salt: "1435660288",
                secretKey: "12345678"
            ) == "f89f9594663708c1605f3d736d01d2d4"
        )

        // Youdao v3 truncate + SHA256
        #expect(TranslationCrypto.youdaoTruncate("hello") == "hello")
        let longQuery = "1234567890abcdefghij12345"
        #expect(TranslationCrypto.youdaoTruncate(longQuery) == "123456789025fghij12345")
        #expect(
            TranslationCrypto.youdaoSign(
                appKey: "appK",
                query: longQuery,
                salt: "salt1",
                curtime: "1700000000",
                appSecret: "secK"
            ) == "65275f9a666782d8ccfb3df4aa4ef1c71a5b93c1eadbcfe51375dbf50ffa89ea"
        )

        // Tencent TC3-HMAC-SHA256
        let tcPayload = Data(#"{"ProjectId":0,"Source":"en","SourceText":"hello","Target":"zh"}"#.utf8)
        let tcAuth = TranslationCrypto.tencentTC3Authorization(
            secretId: "test-tencent-secret-id",
            secretKey: "test-tencent-secret-key",
            host: "tmt.tencentcloudapi.com",
            service: "tmt",
            action: "TextTranslate",
            contentType: "application/json; charset=utf-8",
            payload: tcPayload,
            timestamp: 1767225600
        )
        #expect(
            tcAuth
                == "TC3-HMAC-SHA256 Credential=test-tencent-secret-id/2026-01-01/tmt/tc3_request, SignedHeaders=content-type;host;x-tc-action, Signature=28542e43c2bb50e739b9a00183797dec370e96def9aebd975567a3db55cca1a8"
        )

        // Aliyun RPC v2 HMAC-SHA1
        let aliParams: [String: String] = [
            "AccessKeyId": "testid",
            "Action": "TranslateGeneral",
            "Format": "JSON",
            "FormatType": "text",
            "RegionId": "cn-hangzhou",
            "Scene": "general",
            "SignatureMethod": "HMAC-SHA1",
            "SignatureNonce": "nonce-1",
            "SignatureVersion": "1.0",
            "SourceLanguage": "en",
            "SourceText": "hello world",
            "TargetLanguage": "zh",
            "Timestamp": "2026-01-01T00:00:00Z",
            "Version": "2018-10-12",
        ]
        #expect(
            TranslationCrypto.aliyunRPCSignature(
                method: "POST",
                parameters: aliParams,
                accessKeySecret: "testsecret"
            ) == "/evEfK5emMTwkCPPlzMKlrSuP+4="
        )
    }

    @Test func bingWebPageAndResponseParsing() throws {
        let html = """
        <script>IG:"55D7104E063B";</script>
        <div id="rich" data-iid="translator.5023"></div>
        <script>var params_AbusePreventionHelper = [1797519402079,"tok+en/1==",3600000];</script>
        """
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let session = try #require(TranslationParsers.parseBingTranslatorPage(html: html, host: "www.bing.com", now: now))
        #expect(session.ig == "55D7104E063B")
        #expect(session.iid == "translator.5023")
        #expect(session.key == "1797519402079")
        #expect(session.token == "tok+en/1==")
        #expect(session.expiresAt > now.addingTimeInterval(3000))

        let fallbackIIDHTML = #"IG:"ABC";params_AbusePreventionHelper=[123,"tok",60000];"#
        let fallbackSession = try #require(TranslationParsers.parseBingTranslatorPage(html: fallbackIIDHTML, host: "cn.bing.com", now: now))
        #expect(fallbackSession.iid == "translator.5024")
        #expect(TranslationParsers.parseBingTranslatorPage(html: "<html></html>", host: "www.bing.com") == nil)

        let okJSON = Data(#"[{"translations":[{"text":"你好，世界","to":"zh-Hans","transliteration":{"text":"Nǐ hǎo, shìjiè","script":"Latn"}}],"detectedLanguage":{"language":"en"}}]"#.utf8)
        let okOutcome = try TranslationParsers.parseBingResponse(okJSON, source: .auto, target: .zhCN, originalText: "Hello world")
        guard case .success(let okResult) = okOutcome else {
            Issue.record("Expected Bing success outcome")
            return
        }
        #expect(okResult.translatedText == "你好，世界")
        #expect(okResult.detectedSource == .en)
        #expect(okResult.pronunciation == "Nǐ hǎo, shìjiè")

        let expiredJSON = Data(#"{"statusCode":401,"errorMessage":"Token expired"}"#.utf8)
        let expiredOutcome = try TranslationParsers.parseBingResponse(expiredJSON, source: .auto, target: .zhCN, originalText: "Hello")
        #expect(expiredOutcome == .sessionExpired)
    }

    @Test func googleAndMyMemoryParsing() throws {
        let autoJSON = Data(#"[["你好世界。\n早上好！","en"]]"#.utf8)
        let autoRes = try TranslationParsers.parseGoogleTranslateTResponse(
            autoJSON,
            source: .auto,
            target: .zhCN,
            originalText: "Hello world.\nGood morning!"
        )
        #expect(autoRes.translatedText == "你好世界。\n早上好！")
        #expect(autoRes.detectedSource == .en)
        #expect(autoRes.providerName == "Google")

        let explicitJSON = Data(#"["你好世界"]"#.utf8)
        let explicitRes = try TranslationParsers.parseGoogleTranslateTResponse(
            explicitJSON,
            source: .en,
            target: .zhCN,
            originalText: "Hello world"
        )
        #expect(explicitRes.translatedText == "你好世界")
        #expect(explicitRes.detectedSource == .en)

        let gtxJSON = Data(#"[[["你好","hello",null,"Nǐ hǎo"]],[["interjection",["你好","喂"]]],"en"]"#.utf8)
        let gtxRes = try TranslationParsers.parseGoogleSingleResponse(gtxJSON, source: .auto, target: .zhCN, originalText: "hello")
        #expect(gtxRes.translatedText == "你好")
        #expect(gtxRes.pronunciation == "Nǐ hǎo")
        #expect(gtxRes.dictionaryEntries.first?.partOfSpeech == "interjection")

        let mmJSON = Data(#"{"responseData":{"translatedText":"你好世界"},"quotaFinished":false,"responseStatus":200}"#.utf8)
        let mmRes = try TranslationParsers.parseMyMemoryResponse(mmJSON, source: .en, target: .zhCN, originalText: "Hello world")
        #expect(mmRes.translatedText == "你好世界")
        #expect(mmRes.providerName == "MyMemory")

        let mmQuotaJSON = Data(#"{"responseData":{"translatedText":""},"quotaFinished":true,"responseStatus":429}"#.utf8)
        #expect(throws: TranslationError.self) {
            _ = try TranslationParsers.parseMyMemoryResponse(mmQuotaJSON, source: .en, target: .zhCN, originalText: "Hello")
        }
    }

    @Test func domesticAndCommercialProviderParsers() throws {
        // Baidu
        let bdOK = Data(#"{"from":"en","to":"zh","trans_result":[{"src":"a","dst":"甲"},{"src":"b","dst":"乙"}]}"#.utf8)
        let bdRes = try TranslationParsers.parseBaiduResponse(bdOK, source: .auto, target: .zhCN, originalText: "a\nb")
        guard case .success(let baiduResult) = bdRes else {
            Issue.record("Expected Baidu success")
            return
        }
        #expect(baiduResult.translatedText == "甲\n乙")
        #expect(baiduResult.detectedSource == .en)

        let bdRate = Data(#"{"error_code":"54003","error_msg":"Invalid Access Limit"}"#.utf8)
        #expect(try TranslationParsers.parseBaiduResponse(bdRate, source: .auto, target: .zhCN, originalText: "a") == .rateLimited)

        let bdAuthErr = Data(#"{"error_code":"54001","error_msg":"Invalid Sign"}"#.utf8)
        #expect(throws: TranslationError.self) {
            _ = try TranslationParsers.parseBaiduResponse(bdAuthErr, source: .auto, target: .zhCN, originalText: "a")
        }

        // Tencent
        let txOK = Data(#"{"Response":{"TargetText":"你好世界","Source":"en","Target":"zh","RequestId":"req-1"}}"#.utf8)
        let txRes = try TranslationParsers.parseTencentResponse(txOK, source: .auto, target: .zhCN, originalText: "Hello world")
        #expect(txRes.translatedText == "你好世界")
        #expect(txRes.detectedSource == .en)

        let txErr = Data(#"{"Response":{"Error":{"Code":"AuthFailure.SignatureFailure","Message":"bad sig"},"RequestId":"req-2"}}"#.utf8)
        #expect(throws: TranslationError.self) {
            _ = try TranslationParsers.parseTencentResponse(txErr, source: .auto, target: .zhCN, originalText: "Hello")
        }

        // Youdao
        let ydOK = Data(#"{"errorCode":"0","l":"en2zh-CHS","translation":["你好"],"basic":{"us-phonetic":"həˈloʊ","explains":["int. 你好；喂","n. 表示问候"]}}"#.utf8)
        let ydRes = try TranslationParsers.parseYoudaoResponse(ydOK, source: .auto, target: .zhCN, originalText: "hello")
        #expect(ydRes.translatedText == "你好")
        #expect(ydRes.detectedSource == .en)
        #expect(ydRes.pronunciation == "həˈloʊ")
        #expect(ydRes.dictionaryEntries.count == 2)
        #expect(ydRes.dictionaryEntries[0].partOfSpeech == "int.")

        let ydErr = Data(#"{"errorCode":"202"}"#.utf8)
        #expect(throws: TranslationError.self) {
            _ = try TranslationParsers.parseYoudaoResponse(ydErr, source: .auto, target: .zhCN, originalText: "hello")
        }

        // Aliyun
        let aliOK = Data(#"{"Code":"200","Data":{"Translated":"你好世界","DetectedLanguage":"en"}}"#.utf8)
        let aliRes = try TranslationParsers.parseAliyunResponse(aliOK, source: .auto, target: .zhCN, originalText: "Hello world")
        #expect(aliRes.translatedText == "你好世界")
        #expect(aliRes.detectedSource == .en)

        let aliErr = Data(#"{"Code":"InvalidAccessKeyId.NotFound","Message":"Specified access key is not found."}"#.utf8)
        #expect(throws: TranslationError.serviceError("Specified access key is not found.")) {
            _ = try TranslationParsers.parseAliyunResponse(aliErr, source: .auto, target: .zhCN, originalText: "Hello")
        }

        // Caiyun
        let cyOK = Data(#"{"target":["你好，世界"]}"#.utf8)
        let cyRes = try TranslationParsers.parseCaiyunResponse(cyOK, source: .en, target: .zhCN, originalText: "Hello world")
        #expect(cyRes.translatedText == "你好，世界")

        let cyErr = Data(#"{"message":"Invalid token"}"#.utf8)
        #expect(throws: TranslationError.serviceError("Invalid token")) {
            _ = try TranslationParsers.parseCaiyunResponse(cyErr, source: .en, target: .zhCN, originalText: "Hello")
        }

        // DeepL & DeepLX
        let dlOfficial = Data(#"{"translations":[{"detected_source_language":"EN","text":"你好，世界"}]}"#.utf8)
        let dlRes = try TranslationParsers.parseDeepLResponse(dlOfficial, source: .auto, target: .zhCN, originalText: "Hello world")
        #expect(dlRes.translatedText == "你好，世界")
        #expect(dlRes.detectedSource == .en)

        let dlx = Data(#"{"code":200,"data":"你好世界","source_lang":"EN"}"#.utf8)
        let dlxRes = try TranslationParsers.parseDeepLResponse(dlx, source: .auto, target: .zhCN, originalText: "Hello world")
        #expect(dlxRes.translatedText == "你好世界")
        #expect(dlxRes.detectedSource == .en)

        // OpenAI
        let oaOK = Data(#"{"choices":[{"message":{"content":"你好，世界"}}]}"#.utf8)
        let oaRes = try TranslationParsers.parseOpenAIResponse(oaOK, source: .auto, target: .zhCN, originalText: "Hello world", modelName: "deepseek-chat")
        #expect(oaRes.translatedText == "你好，世界")
        #expect(oaRes.providerName == "deepseek-chat")

        let oaErr = Data(#"{"error":{"message":"Incorrect API key provided"}}"#.utf8)
        #expect(throws: TranslationError.serviceError("Incorrect API key provided")) {
            _ = try TranslationParsers.parseOpenAIResponse(oaErr, source: .auto, target: .zhCN, originalText: "Hello", modelName: "gpt-4o-mini")
        }
    }

    @Test func textChunkingForLongContent() {
        let short = "Hello world"
        #expect(TranslationParsers.splitTextForChunking(short, maxLength: 900) == [short])

        let multi = "First paragraph.\nSecond paragraph.\nThird paragraph."
        let chunks = TranslationParsers.splitTextForChunking(multi, maxLength: 25)
        #expect(chunks.count == 3)
        #expect(chunks.joined(separator: "\n") == multi)
    }
}
