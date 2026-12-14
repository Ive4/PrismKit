// SPDX-License-Identifier: MIT

import AppKit

struct SystemFeature: Identifiable {
    enum Destination: Hashable {
        case pane(String), utility(String), settingsApp, action(SystemQuickAction)

        // Only catalog constants reach Launch Services. A query is never a URL, path or command to execute.
        var url: URL? {
            switch self {
            case .pane(let pane): return URL(string: "x-apple.systempreferences:" + pane)!
            case .utility(let app): return URL(fileURLWithPath: "/System/Applications/Utilities/\(app).app")
            case .settingsApp: return URL(fileURLWithPath: "/System/Applications/System Settings.app")
            case .action: return nil
            }
        }
    }

    let title: String
    let destination: Destination
    let symbol: String
    var id: Destination { destination }
    var isAction: Bool {
        if case .action = destination { return true }
        return false
    }
    var localizedTitle: String { L(title) }
    var category: String {
        switch destination {
        case .utility: return L("系统工具")
        case .action: return L("快捷动作")
        case .pane, .settingsApp: return L("系统设置")
        }
    }

    private let foldedTitle: String
    private let aliases, subjects, needs: [String]
    private let pinyin: PinyinIndex

    init(title: String, destination: Destination, symbol: String, keywords: String, subjects: String = "", needs: String = "") {
        self.title = title
        self.destination = destination
        self.symbol = symbol
        foldedTitle = SystemFeatureQuery.fold(title)
        func words(_ list: String) -> [String] {
            list.split(separator: "|").map { SystemFeatureQuery.fold(String($0)) }.filter { !$0.isEmpty }
        }
        let phonetic = PinyinIndex(text: title)
        self.aliases = words(keywords) + [phonetic.syllables.compactMap(\.first).map(String.init).joined(),
                                          phonetic.syllables.map { String($0) }.joined()]
        self.subjects = words(subjects)
        self.needs = words(needs)
        pinyin = phonetic
    }

    /// “全部”只插入明确命中的功能；“系统”也接受局部名称，并允许浏览。
    static func search(
        _ text: String,
        browse: Bool,
        includeSettingsAndUtilities: Bool = true,
        includeActions: Bool = true,
        allowedAction: ((SystemQuickAction) -> Bool)? = nil
    ) -> [Self] {
        guard includeSettingsAndUtilities || includeActions else { return [] }
        let entries = catalog.filter { entry in
            switch entry.destination {
            case .action(let action):
                guard includeActions else { return false }
                return allowedAction?(action) ?? true
            case .pane, .utility, .settingsApp:
                return includeSettingsAndUtilities
            }
        }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return browse ? entries : [] }
        guard let q = SystemFeatureQuery(text) else { return [] }
        let matches = entries.enumerated().compactMap { offset, entry -> (Int, Int, Self)? in
            let score = q.score(title: entry.foldedTitle, aliases: entry.aliases, subjects: entry.subjects,
                                needs: entry.needs, pinyin: entry.pinyin, broad: browse)
            return score == 0 ? nil : (score, offset, entry)
        }.sorted { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 > $1.0 }
        return matches.prefix(browse ? matches.count : 3).map(\.2)
    }
}

/// 搜索结果和首页的固定项目使用不同的操作与选中标识。
enum LauncherRow: Identifiable {
    case translation(QuickTranslationRowState)
    case calculation(QuickCalcResult)
    case openWindow(OpenWindowItem)
    case file(FileSearchResult), feature(SystemFeature), project(PinnedSearchFolder)
    case dialogFolder(PinnedSearchFolder, DialogFolderSource)
    case finderWindow(CGWindowID, String)
    enum ID: Hashable { case translation(String), calculation(String), openWindow(String), file(String), feature(SystemFeature.Destination), project(String), dialogFolder(String), finderWindow(CGWindowID) }
    var id: ID {
        switch self {
        case .translation(let state): .translation(state.id)
        case .calculation(let calc): .calculation(calc.copyValue + "|" + calc.subtitle)
        case .openWindow(let window): .openWindow(window.id)
        case .file(let file): .file(file.path)
        case .feature(let feature): .feature(feature.id)
        case .project(let folder): .project(folder.path)
        case .dialogFolder(let folder, _): .dialogFolder(folder.path)
        case .finderWindow(let id, _): .finderWindow(id)
        }
    }
    var file: FileSearchResult? {
        if case .file(let f) = self { return f }
        return nil
    }
}
