// SPDX-License-Identifier: MIT

import Foundation

/// 压缩包格式在工作台中的读写与编辑能力分级。
enum ArchiveCapability: String, Codable, Equatable, Sendable {
    /// 支持浏览、局部解压、原地增删改与新建（7z / zip / tar）。
    case writable
    /// 复合套娃归档（.tar.gz / .tgz / .tar.xz / .txz / .tar.bz2 / .tar.zst），透明列目录与局部提取，修改保存走重建。
    case compoundWritable
    /// 单流压缩格式（.gz / .bz2 / .xz / .zst），仅包含单个文件，不支持多文件或目录树增删。
    case singleStream
    /// 只读浏览、预览、测试与解压（rar / iso / cab），支持提取后另存为 7z 或 ZIP。
    case readOnly
    /// 支持读取、解压与新建，不支持在已有包内删改（wim）。
    case createAndExtractOnly

    var canModifyInWorkbench: Bool {
        self == .writable || self == .compoundWritable
    }

    var canCreateNew: Bool {
        self != .readOnly
    }

    var badgeText: String {
        switch self {
        case .writable: L("可读写")
        case .compoundWritable: L("复合包·保存时重建")
        case .singleStream: L("单文件压缩流")
        case .readOnly: L("只读浏览")
        case .createAndExtractOnly: L("支持读取与新建")
        }
    }
}

enum ArchiveFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case sevenZip = "7z"
    case zip = "zip"
    case tar = "tar"
    case targz = "tar.gz"
    case tarxz = "tar.xz"
    case tarbz2 = "tar.bz2"
    case tarzst = "tar.zst"
    case gzip = "gz"
    case bzip2 = "bz2"
    case xz = "xz"
    case zstd = "zst"
    case rar = "rar"
    case iso = "iso"
    case dmg = "dmg"
    case cab = "cab"
    case wim = "wim"

    var id: Self { self }

    var primaryExtension: String { rawValue }

    /// 传给 7zz `-t` 参数的格式名；`.dmg` 永远不经由 `7zz` 处理。
    var sevenZipTypeFlag: String {
        switch self {
        case .sevenZip: "7z"
        case .zip: "zip"
        case .tar: "tar"
        case .targz, .gzip: "gzip"
        case .tarxz, .xz: "xz"
        case .tarbz2, .bzip2: "bzip2"
        case .tarzst, .zstd: "zstd"
        case .rar: "rar"
        case .iso: "iso"
        case .dmg: ""
        case .cab: "cab"
        case .wim: "wim"
        }
    }

    var isDiskImage: Bool {
        self == .dmg
    }

    var displayName: String {
        switch self {
        case .sevenZip: "7z"
        case .zip: "ZIP"
        case .tar: "TAR"
        case .targz: "TAR.GZ (.tgz)"
        case .tarxz: "TAR.XZ (.txz)"
        case .tarbz2: "TAR.BZ2"
        case .tarzst: "TAR.ZST"
        case .gzip: "GZIP (.gz)"
        case .bzip2: "BZIP2 (.bz2)"
        case .xz: "XZ (.xz)"
        case .zstd: "ZSTD (.zst)"
        case .rar: "RAR"
        case .iso: "ISO"
        case .dmg: "DMG"
        case .cab: "CAB"
        case .wim: "WIM"
        }
    }

    var capability: ArchiveCapability {
        switch self {
        case .sevenZip, .zip, .tar:
            return .writable
        case .targz, .tarxz, .tarbz2, .tarzst:
            return .compoundWritable
        case .gzip, .bzip2, .xz, .zstd:
            return .singleStream
        case .rar, .iso, .dmg, .cab:
            return .readOnly
        case .wim:
            return .createAndExtractOnly
        }
    }

    var isCompoundTar: Bool {
        capability == .compoundWritable
    }

    var supportsEncryption: Bool {
        self == .sevenZip || self == .zip
    }

    var supportsHeaderEncryption: Bool {
        self == .sevenZip
    }

    var supportsSplitVolumes: Bool {
        self == .sevenZip || self == .zip || self == .tar
    }

    /// 如果用户选了单流格式但要打包多个文件/文件夹，自动升级为对应 `.tar.*` 格式。
    var multiItemWrappedFormat: ArchiveFormat {
        switch self {
        case .gzip: .targz
        case .bzip2: .tarbz2
        case .xz: .tarxz
        case .zstd: .tarzst
        default: self
        }
    }

    static var creatableFormats: [ArchiveFormat] {
        [.zip, .sevenZip, .tar, .targz, .tarxz, .tarbz2, .tarzst, .wim]
    }

    static let supportedCompoundSuffixes: [(String, ArchiveFormat)] = [
        (".tar.gz", .targz),
        (".tgz", .targz),
        (".tar.xz", .tarxz),
        (".txz", .tarxz),
        (".tar.bz2", .tarbz2),
        (".tbz2", .tarbz2),
        (".tbz", .tarbz2),
        (".tar.zst", .tarzst),
        (".tzst", .tarzst),
    ]

    /// 永久排除出压缩包识别、解压与默认关联的软件/安装器/办公/开发容器扩展名。
    static let excludedSoftwareAndContainerExtensions: Set<String> = [
        "app", "pkg", "mpkg", "ipa", "xip",
        "docx", "xlsx", "pptx", "epub", "jar", "apk", "vsix",
    ]

    static let standardArchiveExtensions: [String] = [
        "zip", "7z", "rar", "tar", "gz", "tgz", "bz2", "tbz", "tbz2",
        "xz", "txz", "zst", "tzst", "cab", "wim",
    ]

    static let diskImageExtensions: [String] = ["dmg", "iso"]

    static let knownExtensions: Set<String> = Set(standardArchiveExtensions + diskImageExtensions)

    static func isExcludedSoftwareOrContainer(_ url: URL) -> Bool {
        excludedSoftwareAndContainerExtensions.contains(url.pathExtension.lowercased())
    }

    static func detect(from url: URL, isDirectory: Bool? = nil) -> ArchiveFormat? {
        if isExcludedSoftwareOrContainer(url) {
            return nil
        }
        if let isDirectory, isDirectory {
            return nil
        }
        if isDirectory == nil {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                return nil
            }
        }
        let lowerName = url.lastPathComponent.lowercased()
        for (suffix, format) in supportedCompoundSuffixes where lowerName.hasSuffix(suffix) {
            return format
        }
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "7z": return .sevenZip
        case "zip": return .zip
        case "tar": return .tar
        case "gz": return .gzip
        case "bz2": return .bzip2
        case "xz": return .xz
        case "zst": return .zstd
        case "rar": return .rar
        case "iso": return .iso
        case "dmg": return .dmg
        case "cab": return .cab
        case "wim": return .wim
        default: return nil
        }
    }

    /// 去掉单层或 `.tar.*` 双层扩展名得到干净的基础名。
    static func archiveBaseName(for url: URL) -> String {
        let name = url.lastPathComponent
        let lower = name.lowercased()
        for (suffix, _) in supportedCompoundSuffixes where lower.hasSuffix(suffix) {
            let trimmed = String(name.dropLast(suffix.count))
            return trimmed.isEmpty ? name : trimmed
        }
        let stem = url.deletingPathExtension().lastPathComponent
        return stem.isEmpty ? name : stem
    }
}

enum ArchiveCompressionLevel: Int, Codable, CaseIterable, Identifiable, Sendable {
    case store = 0
    case fastest = 1
    case fast = 3
    case normal = 5
    case maximum = 7
    case ultra = 9

    var id: Int { rawValue }

    var sevenZipArgument: String { "-mx=\(rawValue)" }

    var title: String {
        switch self {
        case .store: L("仅存储（不压缩）")
        case .fastest: L("极速")
        case .fast: L("较快")
        case .normal: L("标准")
        case .maximum: L("较高")
        case .ultra: L("极限压缩")
        }
    }
}

enum ArchiveDMGOpenBehavior: String, Codable, CaseIterable, Identifiable, Sendable {
    case smartWorkbench
    case systemMount
    case contextMenuOnly

    var id: Self { self }

    var title: String {
        switch self {
        case .smartWorkbench: L("在 PrismKit 智能工作台中打开")
        case .systemMount: L("使用系统原生挂载（DiskImageMounter）")
        case .contextMenuOnly: L("仅右键菜单使用，双击交给系统")
        }
    }
}

enum ArchiveAppArchiveBehavior: String, Codable, CaseIterable, Identifiable, Sendable {
    case promptInstall
    case extractNormally

    var id: Self { self }

    var title: String {
        switch self {
        case .promptInstall: L("打开工作台引导安全安装")
        case .extractNormally: L("按普通压缩包直接解压")
        }
    }
}

enum ArchiveNodeKind: String, Codable, Equatable, Hashable, Sendable {
    case folder
    case file
    case macAppBundle
    case macInstallerPackage
    case applicationsSymlink
}

enum ArchiveExtractDestinationMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case sameFolderSmart
    case desktop
    case downloads
    case askEachTime
    case custom

    var id: Self { self }

    var title: String {
        switch self {
        case .sameFolderSmart: L("当前压缩包所在目录（智能分包）")
        case .desktop: L("桌面")
        case .downloads: L("下载文件夹")
        case .askEachTime: L("每次询问目录")
        case .custom: L("固定自定目录")
        }
    }
}

struct ArchiveCompressPreset: Codable, Equatable, Identifiable, Sendable {
    static let standardZipID = "builtin.compress.zip"
    static let sevenZipUltraID = "builtin.compress.7z-ultra"
    static let sevenZipEncryptedID = "builtin.compress.7z-encrypted"
    static let split1GBID = "builtin.compress.split-1g"

    var id: String
    var name: String
    var format: ArchiveFormat
    var compressionLevel: ArchiveCompressionLevel
    var splitVolumeSpec: String
    var encryptHeaders: Bool
    var excludeSystemHiddenFiles: Bool
    var isBuiltIn: Bool

    static let builtInDefaults: [ArchiveCompressPreset] = [
        ArchiveCompressPreset(
            id: standardZipID,
            name: L("标准 ZIP（通用分享）"),
            format: .zip,
            compressionLevel: .normal,
            splitVolumeSpec: "",
            encryptHeaders: false,
            excludeSystemHiddenFiles: true,
            isBuiltIn: true
        ),
        ArchiveCompressPreset(
            id: sevenZipUltraID,
            name: L("7z 极限压缩"),
            format: .sevenZip,
            compressionLevel: .ultra,
            splitVolumeSpec: "",
            encryptHeaders: false,
            excludeSystemHiddenFiles: true,
            isBuiltIn: true
        ),
        ArchiveCompressPreset(
            id: sevenZipEncryptedID,
            name: L("7z AES-256 加密归档"),
            format: .sevenZip,
            compressionLevel: .maximum,
            splitVolumeSpec: "",
            encryptHeaders: true,
            excludeSystemHiddenFiles: true,
            isBuiltIn: true
        ),
        ArchiveCompressPreset(
            id: split1GBID,
            name: L("7z 1GB 分卷打包"),
            format: .sevenZip,
            compressionLevel: .normal,
            splitVolumeSpec: "1g",
            encryptHeaders: false,
            excludeSystemHiddenFiles: true,
            isBuiltIn: true
        ),
    ]
}

struct ArchiveExtractPreset: Codable, Equatable, Identifiable, Sendable {
    static let smartSameFolderID = "builtin.extract.same-folder"
    static let desktopID = "builtin.extract.desktop"
    static let downloadsID = "builtin.extract.downloads"
    static let askEachTimeID = "builtin.extract.ask"

    var id: String
    var name: String
    var destinationMode: ArchiveExtractDestinationMode
    var customDirectoryPath: String
    var smartRootFolder: Bool
    var moveArchiveToTrashAfterExtract: Bool
    var revealDestinationInFinder: Bool
    var isBuiltIn: Bool

    static let builtInDefaults: [ArchiveExtractPreset] = [
        ArchiveExtractPreset(
            id: smartSameFolderID,
            name: L("智能解压到当前目录"),
            destinationMode: .sameFolderSmart,
            customDirectoryPath: "",
            smartRootFolder: true,
            moveArchiveToTrashAfterExtract: false,
            revealDestinationInFinder: true,
            isBuiltIn: true
        ),
        ArchiveExtractPreset(
            id: desktopID,
            name: L("解压到桌面"),
            destinationMode: .desktop,
            customDirectoryPath: "",
            smartRootFolder: true,
            moveArchiveToTrashAfterExtract: false,
            revealDestinationInFinder: true,
            isBuiltIn: true
        ),
        ArchiveExtractPreset(
            id: downloadsID,
            name: L("解压到下载文件夹"),
            destinationMode: .downloads,
            customDirectoryPath: "",
            smartRootFolder: true,
            moveArchiveToTrashAfterExtract: false,
            revealDestinationInFinder: true,
            isBuiltIn: true
        ),
        ArchiveExtractPreset(
            id: askEachTimeID,
            name: L("选择目录解压…"),
            destinationMode: .askEachTime,
            customDirectoryPath: "",
            smartRootFolder: false,
            moveArchiveToTrashAfterExtract: false,
            revealDestinationInFinder: true,
            isBuiltIn: true
        ),
    ]
}

struct ArchiveEntry: Identifiable, Equatable, Hashable, Sendable {
    var id: String { path }
    var path: String
    var uncompressedSize: Int64
    var compressedSize: Int64
    var modifiedAt: Date?
    var isDirectory: Bool
    var isEncrypted: Bool
    var crc: String?
    var method: String?
    var isStagedAddition: Bool = false
    var isStagedRename: Bool = false
    var isSymlinkToApplications: Bool = false

    var name: String {
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        return components.last.map(String.init) ?? path
    }

    var parentPath: String {
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        guard components.count > 1 else { return "" }
        return components.dropLast().joined(separator: "/")
    }
}

struct ArchivePendingAddition: Identifiable, Equatable, Hashable, Sendable {
    var id = UUID()
    var sourceURL: URL
    /// 写入压缩包内的规范相对路径。
    var targetPath: String
    var isDirectory: Bool
    var size: Int64
}

struct ArchiveDraftChanges: Equatable, Sendable {
    var additions: [ArchivePendingAddition] = []
    var deletions: Set<String> = []
    /// originalArchivePath -> newArchivePath
    var renames: [String: String] = [:]
    var virtualFolders: Set<String> = []

    var isEmpty: Bool {
        additions.isEmpty && deletions.isEmpty && renames.isEmpty && virtualFolders.isEmpty
    }
}

struct ArchiveDisplayNode: Identifiable, Equatable, Hashable, Sendable {
    var id: String { fullPath }
    var name: String
    var fullPath: String
    var isDirectory: Bool
    var uncompressedSize: Int64
    var compressedSize: Int64
    var modifiedAt: Date?
    var isEncrypted: Bool
    var crc: String?
    var method: String?
    var isStagedAddition: Bool
    var isStagedRename: Bool
    var childCount: Int
    var nodeKind: ArchiveNodeKind = .file
    var localFileURL: URL? = nil
}

enum ArchiveTaskKind: String, Sendable {
    case list
    case extract
    case compress
    case save
    case test
    case installEngine
    case mountDMG
    case installApp

    var title: String {
        switch self {
        case .list: L("读取目录")
        case .extract: L("解压")
        case .compress: L("压缩")
        case .save: L("保存压缩包")
        case .test: L("校验完整性")
        case .installEngine: L("安装 7zz 引擎")
        case .mountDMG: L("挂载镜像")
        case .installApp: L("安装应用")
        }
    }
}

enum ArchiveTaskStatus: Equatable, Sendable {
    case running
    case succeeded
    case failed(String)
    case cancelled
}

struct ArchiveTaskItem: Identifiable, Equatable, Sendable {
    let id: UUID
    let kind: ArchiveTaskKind
    let title: String
    let subtitle: String
    var progress: Double
    var currentFile: String?
    var status: ArchiveTaskStatus
    var outputURL: URL?
    let startedAt: Date
    var finishedAt: Date?
}

enum ArchiveEngineError: LocalizedError, Equatable, Sendable {
    case engineNotFound
    case invalidArchivePath
    case unsafeArchiveEntryPath(String)
    case passwordRequired
    case wrongPassword
    case softwareArchiveRequiresWorkbench
    case unsupportedOperation(String)
    case cancelled
    case processFailed(exitCode: Int32, detail: String)
    case engineInstallFailed(String)

    var errorDescription: String? {
        switch self {
        case .engineNotFound:
            return L("尚未安装 7zz 引擎，请先在工作台或设置中一键安装。")
        case .invalidArchivePath:
            return L("找不到指定的压缩包或目标路径。")
        case .unsafeArchiveEntryPath(let path):
            return String(format: L("检测到不安全的压缩包路径（已拦截）：%@"), path)
        case .passwordRequired:
            return L("此压缩包已加密，请输入密码。")
        case .wrongPassword:
            return L("密码不正确，请重新输入。")
        case .softwareArchiveRequiresWorkbench:
            return L("此压缩包包含 macOS 应用或安装器，已转到工作台引导安装。")
        case .unsupportedOperation(let msg):
            return msg
        case .cancelled:
            return L("操作已取消。")
        case .processFailed(let code, let detail):
            let clean = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty
                ? String(format: L("7zz 执行失败（退出码 %ld）"), Int(code))
                : clean
        case .engineInstallFailed(let reason):
            return String(format: L("7zz 引擎安装失败：%@"), reason)
        }
    }
}
