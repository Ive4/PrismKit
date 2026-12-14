// SPDX-License-Identifier: MIT

import AppKit

/// 已安装的终端或代码编辑器选项。
struct AppLauncherOption: Equatable, Identifiable {
    let bundleID: String
    let name: String
    let appURL: URL

    var id: String { bundleID }
}

/// 检测已安装的终端和代码编辑器，并提供打开及 Shell 路径转义能力。
enum FileSearchAppLaunchers {
    static let terminalBundleIDs: [String] = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "dev.warp.Warp-Stable",
        "com.mitchellh.ghostty",
        "com.github.wez.wezterm",
        "net.kovidgoyal.kitty",
    ]

    static let editorBundleIDs: [String] = [
        "com.microsoft.VSCode",
        "com.todesktop.230313mzl4w4u92",
        "dev.zed.Zed",
        "com.sublimetext.4",
        "com.apple.dt.Xcode",
    ]

    static func availableTerminals() -> [AppLauncherOption] {
        installedOptions(for: terminalBundleIDs)
    }

    static func availableEditors() -> [AppLauncherOption] {
        installedOptions(for: editorBundleIDs)
    }

    /// 在指定终端中打开目标目录（若传入普通文件则取其所在父目录）。
    static func openInTerminal(_ url: URL, app: AppLauncherOption) {
        let targetDir = targetDirectory(for: url)
        NSWorkspace.shared.open([targetDir], withApplicationAt: app.appURL, configuration: NSWorkspace.OpenConfiguration())
    }

    /// 在指定代码编辑器中打开文件或目录。
    static func openInEditor(_ url: URL, app: AppLauncherOption) {
        NSWorkspace.shared.open([url], withApplicationAt: app.appURL, configuration: NSWorkspace.OpenConfiguration())
    }

    /// POSIX Shell 单引号安全转义。
    static func shellQuotedPath(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func targetDirectory(for url: URL) -> URL {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) {
            if isDir.boolValue && !NSWorkspace.shared.isFilePackage(atPath: url.path) {
                return url
            }
            return url.deletingLastPathComponent()
        }
        return url.hasDirectoryPath ? url : url.deletingLastPathComponent()
    }

    private static func installedOptions(for bundleIDs: [String]) -> [AppLauncherOption] {
        var seen: Set<String> = []
        var result: [AppLauncherOption] = []
        for bundleID in bundleIDs {
            guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.standardizedFileURL,
                  seen.insert(appURL.path).inserted
            else { continue }
            var displayName = FileManager.default.displayName(atPath: appURL.path)
            if displayName.hasSuffix(".app") { displayName.removeLast(4) }
            let name = displayName.isEmpty ? bundleID : displayName
            result.append(AppLauncherOption(bundleID: bundleID, name: name, appURL: appURL))
        }
        return result
    }
}
