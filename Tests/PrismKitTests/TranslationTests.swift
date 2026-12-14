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

    @Test func configBackwardCompatibilityAndContextMenuToggle() throws {
        let emptyJSON = Data("{}".utf8)
        let decoded = try JSONDecoder().decode(AppConfig.self, from: emptyJSON)
        #expect(decoded.translation.enabled)
        #expect(decoded.translation.searchPrefixEnabled)
        #expect(decoded.translation.contextMenuEnabled)
        #expect(decoded.translation.provider == .builtIn)

        var custom = AppConfig()
        custom.translation.contextMenuEnabled = false
        custom.translation.searchPrefixEnabled = false
        custom.translation.provider = .bing
        let data = try JSONEncoder().encode(custom)
        let roundTrip = try JSONDecoder().decode(AppConfig.self, from: data)
        #expect(!roundTrip.translation.contextMenuEnabled)
        #expect(!roundTrip.translation.searchPrefixEnabled)
        #expect(roundTrip.translation.provider == .bing)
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
}
