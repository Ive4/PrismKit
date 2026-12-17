// SPDX-License-Identifier: MIT

import Darwin
import Foundation

enum ChatAppKind: String, CaseIterable, Identifiable, Hashable, Sendable {
    case wechat
    case wecom
    case qq
    case dingtalk
    case feishu
    case telegram
    case ime
    case discord
    case slack

    var id: Self { self }

    var title: String {
        switch self {
        case .wechat: L("微信")
        case .wecom: L("企业微信")
        case .qq: "QQ"
        case .dingtalk: L("钉钉")
        case .feishu: L("飞书")
        case .telegram: "Telegram"
        case .ime: "iMe"
        case .discord: "Discord"
        case .slack: "Slack"
        }
    }

    var symbol: String {
        switch self {
        case .wechat: "message.fill"
        case .wecom: "building.2.fill"
        case .qq: "bubble.left.and.bubble.right.fill"
        case .dingtalk: "paperplane.fill"
        case .feishu: "bird.fill"
        case .telegram, .ime: "paperplane.circle.fill"
        case .discord: "headphones"
        case .slack: "number.square.fill"
        }
    }

    var subtitle: String {
        switch self {
        case .wechat: L("仅扫描缓存、临时文件与本地图片/视频/附件副本，绝不碰触聊天记录数据库")
        case .wecom: L("清理企业微信缓存与本地媒体文件副本，保留会话与企业账号配置")
        case .qq: L("清理 QQ / QQ NT 临时图片、视频与缩略图缓存，绝不删除 nt_db 消息库")
        case .dingtalk: L("清理钉钉网页缓存、图片/视频缓存及日志（保留本地消息与账号状态）")
        case .feishu: L("清理飞书 LarkShell 缓存、SDK 日志与媒体预览副本（不删云端文档）")
        case .telegram: L("清理 Telegram 本地媒体缓存与崩溃转储，保留账号登录状态")
        case .ime: L("清理 iMe Desktop 媒体与运行缓存，保留登录会话（不删 key_datas）")
        case .discord: L("清理 Discord 网页与编译缓存（保留账号登录与语音设置）")
        case .slack: L("清理 Slack 浏览器缓存与崩溃转储（保留工作区登录状态）")
        }
    }

    var bundleIDs: [String] {
        switch self {
        case .wechat: ["com.tencent.xinwechat"]
        case .wecom: ["com.tencent.weworkmac", "com.tencent.macwxwork"]
        case .qq: ["com.tencent.qq"]
        case .dingtalk: ["com.alibaba.dingtalkmac", "com.dingtalk.mac"]
        case .feishu: ["com.electron.lark", "com.bytedance.feishu", "com.larksuite.lark"]
        case .telegram: ["ru.keepcoder.telegram"]
        case .ime: ["com.ime.ime"]
        case .discord: ["com.hnc.discord"]
        case .slack: ["com.tinyspeck.slackmacgap"]
        }
    }
}

enum ChatCacheCategory: String, CaseIterable, Identifiable, Hashable, Sendable {
    case cache
    case media
    case files

    var id: Self { self }

    var title: String {
        switch self {
        case .cache: L("缓存与临时")
        case .media: L("图片与视频")
        case .files: L("收发文件")
        }
    }

    var recommendation: CleanerRecommendationLevel {
        switch self {
        case .cache: .recommended
        case .media, .files: .optional
        }
    }
}

struct ChatCacheItem: Identifiable, Equatable, Sendable {
    let id: String
    let app: ChatAppKind
    let category: ChatCacheCategory
    let title: String
    let subtitle: String
    let path: String
    let displayPath: String
    let sizeText: String
    let estimatedBytes: Int64

    var recommendation: CleanerRecommendationLevel {
        category.recommendation
    }

    func toPreviewItem() -> MolePreviewItem {
        MolePreviewItem(
            id: id,
            section: app.title,
            title: title,
            path: path,
            sizeText: sizeText,
            estimatedBytes: estimatedBytes
        )
    }
}

struct ChatAppSummary: Identifiable, Equatable, Sendable {
    var id: ChatAppKind { app }
    let app: ChatAppKind
    let items: [ChatCacheItem]
    let totalBytes: Int64
    let isPermissionRestricted: Bool
}

struct ChatScanResult: Equatable, Sendable {
    let items: [ChatCacheItem]
    let restrictedApps: [ChatAppKind]
}

/// 常见聊天与办公通讯软件清理扫描器：
/// - 覆盖微信 3.x/4.x、企业微信、QQ/QQ NT、钉钉、飞书（LarkShell/Feishu）、Telegram/iMe、Discord 与 Slack。
/// - 严格绕过聊天数据库与账号登录状态（`db_storage`、`msg_*.db`、`nt_db`、`key_datas`、`Local Storage`、`Cookies`），只清理缓存、临时目录或显式媒体/附件副本。
/// - 对受 macOS TCC 沙盒保护的容器目录实时识别 `EPERM`/`EACCES`，引导用户按需授予「完全磁盘访问权限」。
enum ChatAppCleanerScanner {
    private struct CandidateTarget: Sendable {
        let app: ChatAppKind
        let category: ChatCacheCategory
        let title: String
        let subtitle: String
        let standardizedPath: String
    }

    static func scan(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        whitelistPatterns: [String] = [],
        onProgress: @escaping @Sendable (String, Int64) -> Void = { _, _ in }
    ) async -> ChatScanResult {
        let home = CleanerByteCalculator.standardizedPath(homeDirectory.path)
        var restrictedAppsSet: Set<ChatAppKind> = []
        var rawCandidates: [CandidateTarget] = []

        func probeAccess(_ path: String, app: ChatAppKind) -> Bool {
            var st = stat()
            guard Darwin.lstat(path, &st) == 0,
                  (st.st_mode & S_IFMT) != S_IFLNK
            else { return false }

            if (st.st_mode & S_IFMT) == S_IFDIR {
                let fd = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                if fd < 0 {
                    if errno == EPERM || errno == EACCES {
                        restrictedAppsSet.insert(app)
                    }
                    return false
                }
                Darwin.close(fd)
            }
            return true
        }

        func addTarget(
            app: ChatAppKind,
            category: ChatCacheCategory,
            title: String,
            subtitle: String,
            path: String
        ) {
            let std = CleanerByteCalculator.standardizedPath(path)
            guard probeAccess(std, app: app) else { return }
            guard MoleSelectedPathGuard.isSafeSelectedPath(std, homeDirectory: homeDirectory) else { return }
            if whitelistPatterns.contains(where: {
                MoleWhitelistStore.matches(path: std, pattern: $0, homeDirectory: homeDirectory)
            }) {
                return
            }
            rawCandidates.append(CandidateTarget(
                app: app,
                category: category,
                title: title,
                subtitle: subtitle,
                standardizedPath: std
            ))
        }

        // MARK: 1. 微信（WeChat 4.x xwechat_files + 3.x + 沙盒容器缓存）
        let wechatDocs = "\(home)/Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files"
        if probeAccess(wechatDocs, app: .wechat) {
            let skipAccounts: Set<String> = ["all_users", "backup", "wmpf", "login"]
            for acc in readSubdirs(path: wechatDocs) where !skipAccounts.contains(acc.lowercased()) {
                let accRoot = "\(wechatDocs)/\(acc)"
                let specs: [(rel: String, cat: ChatCacheCategory, title: String, sub: String)] = [
                    ("cache", .cache, L("微信 4.x 临时缓存"), L("可再生运行缓存，不影响聊天数据库")),
                    ("temp", .cache, L("微信 4.x 临时目录"), L("临时预览与下载中间文件")),
                    ("log", .cache, L("微信 4.x 运行日志"), L("历史运行诊断日志")),
                    ("msg/video", .media, L("微信 4.x 视频缓存"), L("聊天中缓存的本地视频（不含文字记录）")),
                    ("msg/image", .media, L("微信 4.x 图片缓存"), L("聊天中缓存的本地图片（不含文字记录）")),
                    ("msg/pic", .media, L("微信 4.x 图片缓存"), L("聊天中缓存的本地图片（不含文字记录）")),
                    ("msg/attach", .files, L("微信 4.x 聊天附件"), L("聊天中接收或打开的本地文件副本")),
                    ("msg/file", .files, L("微信 4.x 聊天文件"), L("聊天中接收或保存的文件目录")),
                ]
                for s in specs {
                    addTarget(app: .wechat, category: s.cat, title: s.title, subtitle: s.sub, path: "\(accRoot)/\(s.rel)")
                }
            }
        }

        let wechatLegacyRoot = "\(home)/Library/Containers/com.tencent.xinWeChat/Data/Library/Application Support/com.tencent.xinWeChat"
        if probeAccess(wechatLegacyRoot, app: .wechat) {
            for ver in readSubdirs(path: wechatLegacyRoot) {
                let verDir = "\(wechatLegacyRoot)/\(ver)"
                for acc in readSubdirs(path: verDir) where !acc.hasPrefix(".") && acc.lowercased() != "all users" {
                    let accRoot = "\(verDir)/\(acc)"
                    let specs: [(rel: String, cat: ChatCacheCategory, title: String, sub: String)] = [
                        ("Message/MessageTemp", .media, L("微信聊天图片/视频/文件临时缓存"), L("微信聊天加载的图片视频及临时副本，不动用 msg_*.db")),
                        ("Avatar", .cache, L("微信头像缓存"), L("联系人头像缩略图缓存，可自动重拉")),
                        ("Cache", .cache, L("微信运行缓存"), L("客户端运行临时缓存")),
                        ("Temp", .cache, L("微信临时目录"), L("临时传输及预览文件")),
                        ("Log", .cache, L("微信运行日志"), L("客户端历史运行日志")),
                        ("Stickers", .cache, L("微信表情缓存"), L("收藏与聊天表情缓存（可重拉）")),
                        ("WebView", .cache, L("微信内置网页缓存"), L("小程序及公众号网页浏览缓存")),
                    ]
                    for s in specs {
                        addTarget(app: .wechat, category: s.cat, title: s.title, subtitle: s.sub, path: "\(accRoot)/\(s.rel)")
                    }
                }
            }
        }

        addTarget(
            app: .wechat,
            category: .cache,
            title: L("微信沙盒容器缓存"),
            subtitle: L("沙盒容器级网络与图片缓存"),
            path: "\(home)/Library/Containers/com.tencent.xinWeChat/Data/Library/Caches"
        )
        addTarget(
            app: .wechat,
            category: .cache,
            title: L("微信共享组临时缓存"),
            subtitle: L("微信 App Group 缓存目录"),
            path: "\(home)/Library/Group Containers/5A4RE8SF68.com.tencent.xinWeChat/Caches"
        )

        // MARK: 2. 企业微信（WeCom）
        let wecomContainers = [
            "\(home)/Library/Containers/com.tencent.WeWorkMac",
            "\(home)/Library/Containers/com.tencent.MacWXWork",
        ]
        for container in wecomContainers {
            let cachesDir = "\(container)/Data/Library/Caches"
            addTarget(app: .wecom, category: .cache, title: L("企业微信容器缓存"), subtitle: L("企业微信应用容器缓存"), path: cachesDir)

            let profilesDir = "\(container)/Data/Documents/Profiles"
            if probeAccess(profilesDir, app: .wecom) {
                for profile in readSubdirs(path: profilesDir) {
                    let profileCache = "\(profilesDir)/\(profile)/Caches"
                    let specs: [(rel: String, cat: ChatCacheCategory, title: String, sub: String)] = [
                        ("Temp", .cache, L("企业微信临时缓存"), L("临时传输及预览文件")),
                        ("Thumb", .cache, L("企业微信缩略图缓存"), L("媒体缩略图缓存")),
                        ("Emotion", .cache, L("企业微信表情缓存"), L("聊天表情缓存")),
                        ("Avator", .cache, L("企业微信头像缓存"), L("联系人头像缓存")),
                        ("Image", .media, L("企业微信图片缓存"), L("会话接收的图片缓存副本")),
                        ("Video", .media, L("企业微信视频缓存"), L("会话接收的视频缓存副本")),
                        ("Voice", .media, L("企业微信语音缓存"), L("缓存的语音消息文件")),
                        ("File", .files, L("企业微信收发文件"), L("工作聊天接收的本地文件副本")),
                    ]
                    for s in specs {
                        addTarget(app: .wecom, category: s.cat, title: s.title, subtitle: s.sub, path: "\(profileCache)/\(s.rel)")
                    }
                }
            }

            let wxworkData = "\(container)/Data/Library/Application Support/WXWork/Data"
            if probeAccess(wxworkData, app: .wecom) {
                for corp in readSubdirs(path: wxworkData) {
                    let corpDir = "\(wxworkData)/\(corp)"
                    for sub in ["Cache", "Temp", "Log"] {
                        addTarget(app: .wecom, category: .cache, title: L("企业微信 %@ 缓存", sub), subtitle: L("企业微信临时运行与日志缓存"), path: "\(corpDir)/\(sub)")
                    }
                    addTarget(app: .wecom, category: .media, title: L("企业微信图片缓存"), subtitle: L("本地图片副本"), path: "\(corpDir)/Image")
                    addTarget(app: .wecom, category: .media, title: L("企业微信视频缓存"), subtitle: L("本地视频副本"), path: "\(corpDir)/Video")
                    addTarget(app: .wecom, category: .files, title: L("企业微信文件副本"), subtitle: L("会话接收文件副本"), path: "\(corpDir)/File")
                }
            }
        }

        // MARK: 3. QQ / QQ NT
        let qqRoot = "\(home)/Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ"
        addTarget(
            app: .qq,
            category: .cache,
            title: L("QQ 容器缓存"),
            subtitle: L("QQ 应用级系统缓存"),
            path: "\(home)/Library/Containers/com.tencent.qq/Data/Library/Caches"
        )
        if probeAccess(qqRoot, app: .qq) {
            for acc in readSubdirs(path: qqRoot) {
                let accDir = "\(qqRoot)/\(acc)"
                let ntData = "\(accDir)/nt_qq/nt_data"
                if probeAccess(ntData, app: .qq) {
                    let specs: [(rel: String, cat: ChatCacheCategory, title: String, sub: String)] = [
                        ("Cache", .cache, L("QQ NT 临时缓存"), L("QQ NT 运行与资源缓存")),
                        ("Thumb", .cache, L("QQ NT 缩略图缓存"), L("聊天缩略图缓存")),
                        ("Emoji", .cache, L("QQ NT 表情缓存"), L("表情包缓存")),
                        ("Pic", .media, L("QQ NT 图片缓存"), L("聊天图片本地缓存（保留 nt_db）")),
                        ("Video", .media, L("QQ NT 视频缓存"), L("聊天视频本地缓存（保留 nt_db）")),
                        ("Ptt", .media, L("QQ NT 语音缓存"), L("缓存的语音消息文件")),
                        ("File", .files, L("QQ NT 接收文件"), L("聊天传输的本地文件副本")),
                    ]
                    for s in specs {
                        addTarget(app: .qq, category: s.cat, title: s.title, subtitle: s.sub, path: "\(ntData)/\(s.rel)")
                    }
                }
                for sub in ["nt_temp", "Cache", "Logs"] {
                    addTarget(app: .qq, category: .cache, title: L("QQ NT %@ 缓存", sub), subtitle: L("QQ NT 临时与诊断数据"), path: "\(accDir)/nt_qq_global/\(sub)")
                }
                // 兼容经典 QQ 子目录
                for (sub, cat, title) in [
                    ("Cache", ChatCacheCategory.cache, L("QQ 临时缓存")),
                    ("Temp", .cache, L("QQ 临时目录")),
                    ("Image", .media, L("QQ 图片缓存")),
                    ("Video", .media, L("QQ 视频缓存")),
                    ("FileRecv", .files, L("QQ 接收文件")),
                ] {
                    addTarget(app: .qq, category: cat, title: title, subtitle: L("QQ 本地媒体与缓存目录"), path: "\(accDir)/\(sub)")
                }
            }
        }

        // MARK: 4. 钉钉（DingTalk）
        let dingTalkRoots = [
            "\(home)/Library/Application Support/DingTalkMac",
            "\(home)/Library/Caches/DingTalk",
            "\(home)/Library/Containers/com.dingtalk.mac/Data/Library/Caches",
            "\(home)/Library/Containers/com.alibaba.DingTalkMac/Data/Library/Caches",
        ]
        for root in dingTalkRoots {
            for sub in ["Cache", "GPUCache", "Code Cache", "Logs", "temp", "web_cache"] {
                addTarget(app: .dingtalk, category: .cache, title: L("钉钉 %@ 缓存", sub), subtitle: L("钉钉运行与网页组件缓存"), path: "\(root)/\(sub)")
            }
            addTarget(app: .dingtalk, category: .media, title: L("钉钉图片缓存"), subtitle: L("会话图片预览缓存"), path: "\(root)/ImageCache")
            addTarget(app: .dingtalk, category: .media, title: L("钉钉视频缓存"), subtitle: L("会话视频预览缓存"), path: "\(root)/VideoCache")
            addTarget(app: .dingtalk, category: .files, title: L("钉钉文件缓存"), subtitle: L("群聊文档预览与附件缓存"), path: "\(root)/FileCache")
        }

        // MARK: 5. 飞书（Feishu / LarkShell）
        let feishuRoots = [
            "\(home)/Library/Application Support/LarkShell",
            "\(home)/Library/Application Support/Feishu",
            "\(home)/Library/Containers/com.electron.lark/Data/Library/Application Support/LarkShell",
        ]
        for root in feishuRoots {
            for sub in ["Cache", "Code Cache", "GPUCache", "DawnCache", "logs", "web_cache", "Crashpad"] {
                addTarget(app: .feishu, category: .cache, title: L("飞书 %@ 缓存", sub), subtitle: L("飞书 Chromium 内核与日志缓存"), path: "\(root)/\(sub)")
            }
            let sdkStorage = "\(root)/sdk_storage"
            if probeAccess(sdkStorage, app: .feishu) {
                for uid in readSubdirs(path: sdkStorage) {
                    let uidDir = "\(sdkStorage)/\(uid)"
                    for sub in ["cache", "log"] {
                        addTarget(app: .feishu, category: .cache, title: L("飞书 SDK %@ 缓存", sub), subtitle: L("飞书账号运行时可再生缓存"), path: "\(uidDir)/\(sub)")
                    }
                    for sub in ["image", "video"] {
                        addTarget(app: .feishu, category: .media, title: L("飞书图片/视频缓存"), subtitle: L("聊天缓存媒体副本（不影响云端消息）"), path: "\(uidDir)/\(sub)")
                    }
                    addTarget(app: .feishu, category: .files, title: L("飞书本地文件副本"), subtitle: L("聊天下发的本地文件缓存"), path: "\(uidDir)/file")
                }
            }
        }

        // MARK: 6. iMe / Telegram（绝不碰账号 key_datas）
        let tgConfigs: [(app: ChatAppKind, base: String, name: String)] = [
            (.ime, "\(home)/Library/Application Support/iMe Desktop", "iMe"),
            (.telegram, "\(home)/Library/Application Support/Telegram Desktop", "Telegram"),
            (.telegram, "\(home)/Library/Group Containers/6N38VWS5BX.ru.keepcoder.Telegram/appstore", "Telegram"),
        ]
        for cfg in tgConfigs {
            addTarget(app: cfg.app, category: .cache, title: L("%@ 缓存", cfg.name), subtitle: L("贴纸与索引缓存（保留登录态）"), path: "\(cfg.base)/tdata/user_data/cache")
            addTarget(app: cfg.app, category: .media, title: L("%@ 媒体缓存", cfg.name), subtitle: L("聊天图片与短视频本地缓存"), path: "\(cfg.base)/tdata/user_data/media_cache")
            addTarget(app: cfg.app, category: .cache, title: L("%@ 崩溃转储", cfg.name), subtitle: L("历史崩溃日志转储"), path: "\(cfg.base)/tdata/dumps")
        }

        // MARK: 7. Discord / Slack
        for (app, base, label) in [
            (ChatAppKind.discord, "\(home)/Library/Application Support/discord", "Discord"),
            (.slack, "\(home)/Library/Application Support/Slack", "Slack"),
        ] {
            for sub in ["Cache", "Code Cache", "GPUCache", "DawnCache", "Crashpad", "logs"] {
                addTarget(app: app, category: .cache, title: L("%@ %@ 缓存", label, sub), subtitle: L("网页端运行与日志缓存（保留登录态）"), path: "\(base)/\(sub)")
            }
        }

        // 去重候选路径
        var seenPaths: Set<String> = []
        let candidates = rawCandidates.filter { seenPaths.insert($0.standardizedPath).inserted }

        guard !candidates.isEmpty, !Task.isCancelled else {
            onProgress("", 0)
            return ChatScanResult(
                items: [],
                restrictedApps: restrictedAppsSet.sorted { $0.title < $1.title }
            )
        }

        let maxConcurrency = min(8, max(4, ProcessInfo.processInfo.activeProcessorCount))
        let items = await withTaskGroup(of: ChatCacheItem?.self, returning: [ChatCacheItem].self) { group in
            var index = 0
            var collected: [ChatCacheItem] = []

            func enqueue(_ cand: CandidateTarget) {
                group.addTask(priority: .userInitiated) {
                    guard !Task.isCancelled else { return nil }
                    let bytes = await FastDirectorySizer.directorySize(path: cand.standardizedPath)
                    guard !Task.isCancelled, bytes > 0 else { return nil }
                    let display = MoleModuleParsers.abbreviateHomePath(cand.standardizedPath, homeDirectory: homeDirectory)
                    return ChatCacheItem(
                        id: cand.standardizedPath,
                        app: cand.app,
                        category: cand.category,
                        title: cand.title,
                        subtitle: cand.subtitle,
                        path: cand.standardizedPath,
                        displayPath: display,
                        sizeText: CleanerByteFormatter.format(bytes),
                        estimatedBytes: bytes
                    )
                }
            }

            while index < min(maxConcurrency, candidates.count) {
                enqueue(candidates[index])
                index += 1
            }

            var cumulative: Int64 = 0
            while let item = await group.next() {
                if let item {
                    collected.append(item)
                    cumulative += item.estimatedBytes
                    onProgress("\(item.app.title) · \(item.title)", cumulative)
                }
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                if index < candidates.count {
                    enqueue(candidates[index])
                    index += 1
                }
            }
            return collected
        }

        let sortedItems = items.sorted { lhs, rhs in
            if lhs.estimatedBytes != rhs.estimatedBytes {
                return lhs.estimatedBytes > rhs.estimatedBytes
            }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
        let total = sortedItems.reduce(Int64(0)) { $0 + max(0, $1.estimatedBytes) }
        onProgress("", total)

        return ChatScanResult(
            items: sortedItems,
            restrictedApps: restrictedAppsSet.sorted { $0.title < $1.title }
        )
    }

    static func summarizeByApp(
        _ items: [ChatCacheItem],
        restrictedApps: [ChatAppKind]
    ) -> [ChatAppSummary] {
        var grouped: [ChatAppKind: [ChatCacheItem]] = [:]
        for item in items {
            grouped[item.app, default: []].append(item)
        }
        let restrictedSet = Set(restrictedApps)
        let allApps = Set(grouped.keys).union(restrictedSet)
        return allApps.map { app in
            let appItems = (grouped[app] ?? []).sorted { lhs, rhs in
                if lhs.estimatedBytes != rhs.estimatedBytes {
                    return lhs.estimatedBytes > rhs.estimatedBytes
                }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
            let total = appItems.reduce(Int64(0)) { $0 + max(0, $1.estimatedBytes) }
            return ChatAppSummary(
                app: app,
                items: appItems,
                totalBytes: total,
                isPermissionRestricted: restrictedSet.contains(app) && appItems.isEmpty
            )
        }
        .sorted { lhs, rhs in
            if lhs.totalBytes != rhs.totalBytes {
                return lhs.totalBytes > rhs.totalBytes
            }
            return lhs.app.title < rhs.app.title
        }
    }

    private static func readSubdirs(path: String) -> [String] {
        let fd = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { return [] }
        guard let dir = Darwin.fdopendir(fd) else {
            Darwin.close(fd)
            return []
        }

        var subdirs: [String] = []
        while let entry = Darwin.readdir(dir) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { ptr -> String in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." || name.isEmpty { continue }
            let dType = Int32(entry.pointee.d_type)
            if dType == DT_DIR {
                subdirs.append(name)
            } else if dType == DT_UNKNOWN {
                var childStat = stat()
                if Darwin.fstatat(fd, name, &childStat, AT_SYMLINK_NOFOLLOW) == 0,
                   (childStat.st_mode & S_IFMT) == S_IFDIR
                {
                    subdirs.append(name)
                }
            }
        }
        Darwin.closedir(dir)
        return subdirs
    }
}
