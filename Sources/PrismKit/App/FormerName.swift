// SPDX-License-Identifier: MIT

import AppKit
import ServiceManagement

/// 本程序以前叫 Mac顺（MacShun）、Win顺（WinShun）。应用标识 io.github.lingcore.winshun 和签名证书都沿用改名前的，
/// 所以权限和设置不用重来；这里只把旧名字留下的东西接过来。
enum FormerName {
    /// ~/Library/Application Support/{MacShun,WinShun} 改名为 PrismKit，
    /// ~/Library/Caches/MacShun（跨设备文件传输缓存）改名为 PrismKit。
    /// 要在第一次用到剪贴板历史、同步状态和内容索引之前调用。
    static func moveDataFolder() {
        let fm = FileManager.default
        if let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let new = support.appendingPathComponent("PrismKit", isDirectory: true)
            if !fm.fileExists(atPath: new.path) {
                for legacy in ["MacShun", "WinShun"] {
                    let old = support.appendingPathComponent(legacy, isDirectory: true)
                    guard fm.fileExists(atPath: old.path) else { continue }
                    do {
                        try fm.moveItem(at: old, to: new)
                        Log.app.notice("数据文件夹从 \(legacy, privacy: .public) 改名为 PrismKit")
                        break
                    } catch {
                        Log.app.error("数据文件夹改名失败（\(legacy, privacy: .public)）：\(error.localizedDescription, privacy: .public)")
                    }
                }
            }
        }
        if let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let oldCache = caches.appendingPathComponent("MacShun", isDirectory: true)
            let newCache = caches.appendingPathComponent("PrismKit", isDirectory: true)
            if fm.fileExists(atPath: oldCache.path), !fm.fileExists(atPath: newCache.path) {
                try? fm.moveItem(at: oldCache, to: newCache)
            }
        }
    }

    /// 开着开机自启的话，登记的可能还是旧的 Mac顺.app / Win顺.app：重新登记一次，指向现在的程序。只做一次。
    static func refreshLoginItem() {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let key = "formerName.prismKitLoginItemRefreshed"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        guard SMAppService.mainApp.status == .enabled else {
            UserDefaults.standard.set(true, forKey: key)
            return
        }
        do {
            try SMAppService.mainApp.unregister()
            try SMAppService.mainApp.register()
            UserDefaults.standard.set(true, forKey: key)
            Log.app.notice("开机自启已重新登记到 \(Bundle.main.bundlePath, privacy: .public)")
        } catch {
            Log.app.error("重新登记开机自启失败：\(error.localizedDescription, privacy: .public)")
        }
    }
}
