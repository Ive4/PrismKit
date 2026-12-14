// SPDX-License-Identifier: MIT

import Foundation

/// PrismKit 全量配置的 JSON 迁移快照（含全局设置、常用项目夹与已保存搜索筛选）。
struct PrismKitConfigBackup: Codable, Equatable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int
    var exportedAt: Date
    var appVersion: String
    var config: AppConfig
    var pinnedSearchFolders: [PinnedSearchFolder]
    var savedFileSearches: [SavedFileSearch]
}

enum ConfigBackup {
    private static let pinnedFoldersKey = "fileSearch.pinnedFolders"
    private static let savedFiltersKey = "fileSearch.savedFilters"

    enum BackupError: Error, LocalizedError, Equatable {
        case invalidFormat
        case unsupportedVersion(Int)

        var errorDescription: String? {
            switch self {
            case .invalidFormat:
                L("配置文件格式无效或已损坏")
            case .unsupportedVersion(let version):
                L("配置文件版本不受支持（v%ld），请升级 PrismKit 后再导入", version)
            }
        }
    }

    private struct SchemaHeader: Decodable {
        let schemaVersion: Int
    }

    static func defaultFileName(date: Date = Date()) -> String {
        "PrismKit-config-\(ClipboardFileExport.timestampString(for: date)).json"
    }

    static func exportJSON(
        config: AppConfig,
        defaults: UserDefaults = .standard,
        now: Date = Date(),
        appVersion: String = AppVersion.current
    ) throws -> Data {
        let pinned = PinnedSearchFolders(defaults: defaults).folders
        let saved = SavedFileSearches(defaults: defaults).items
        let backup = PrismKitConfigBackup(
            schemaVersion: PrismKitConfigBackup.currentSchemaVersion,
            exportedAt: now,
            appVersion: appVersion,
            config: config,
            pinnedSearchFolders: pinned,
            savedFileSearches: saved
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(backup)
    }

    static func importJSON(_ data: Data) throws -> PrismKitConfigBackup {
        let jsonObject: Any
        do {
            jsonObject = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw BackupError.invalidFormat
        }
        guard let dictionary = jsonObject as? [String: Any] else {
            throw BackupError.invalidFormat
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        guard let header = try? decoder.decode(SchemaHeader.self, from: data) else {
            throw BackupError.invalidFormat
        }
        guard header.schemaVersion >= 1,
              header.schemaVersion <= PrismKitConfigBackup.currentSchemaVersion else {
            throw BackupError.unsupportedVersion(header.schemaVersion)
        }
        guard dictionary["config"] is [String: Any] else {
            throw BackupError.invalidFormat
        }

        do {
            return try decoder.decode(PrismKitConfigBackup.self, from: data)
        } catch {
            throw BackupError.invalidFormat
        }
    }

    static func apply(
        _ backup: PrismKitConfigBackup,
        to configStore: ConfigStore,
        defaults: UserDefaults = .standard
    ) {
        configStore.config = backup.config
        let encoder = JSONEncoder()
        if let pinnedData = try? encoder.encode(backup.pinnedSearchFolders) {
            defaults.set(pinnedData, forKey: pinnedFoldersKey)
        }
        if let savedData = try? encoder.encode(backup.savedFileSearches) {
            defaults.set(savedData, forKey: savedFiltersKey)
        }
    }
}
