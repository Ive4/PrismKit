// SPDX-License-Identifier: MIT

import Darwin
import Foundation

/// 常见编程语言与开发工具链缓存所属生态分类。
enum DevLanguageEcosystem: String, CaseIterable, Identifiable, Hashable, Sendable {
    case rust
    case go
    case nodejs
    case python
    case swift
    case jvm
    case flutter
    case cpp
    case ruby
    case php
    case dotnet
    case zig
    case packageManager

    var id: Self { self }

    var title: String {
        switch self {
        case .rust: "Rust"
        case .go: "Go"
        case .nodejs: "Node.js"
        case .python: "Python"
        case .swift: "Swift / Xcode"
        case .jvm: "Java / JVM"
        case .flutter: "Flutter / Dart"
        case .cpp: "C / C++"
        case .ruby: "Ruby"
        case .php: "PHP"
        case .dotnet: ".NET"
        case .zig: "Zig"
        case .packageManager: "Homebrew / CLI"
        }
    }

    var symbol: String {
        switch self {
        case .rust: "gearshape.2.fill"
        case .go: "bolt.horizontal.fill"
        case .nodejs: "cube.box.fill"
        case .python: "terminal.fill"
        case .swift: "hammer.fill"
        case .jvm: "cup.and.saucer.fill"
        case .flutter: "sparkles.rectangle.stack.fill"
        case .cpp: "cpu.fill"
        case .ruby: "diamond.fill"
        case .php: "globe"
        case .dotnet: "shippingbox.fill"
        case .zig: "bolt.fill"
        case .packageManager: "mug.fill"
        }
    }

    var subtitle: String {
        switch self {
        case .rust: L("Cargo 注册表、Git 源码检出与 Rustup 下载缓存")
        case .go: L("Go 编译缓存、只读模块缓存与诊断工具缓存")
        case .nodejs: L("npm、pnpm、Yarn、Bun、Deno 与前端工具链缓存")
        case .python: L("pip、uv、Poetry、PDM、静态检查与 Conda 包缓存")
        case .swift: L("SwiftPM、Xcode DerivedData、模拟器与 CocoaPods 缓存")
        case .jvm: L("Gradle、Maven、Coursier、sbt 与 JetBrains IDE 缓存")
        case .flutter: L("Dart Pub 包缓存与代码分析服务缓存")
        case .cpp: L("Clang 模块、ccache、Bazel、vcpkg 与 Conan 缓存")
        case .ruby: L("Bundler 与 RubyGems 下载缓存")
        case .php: L("Composer 依赖下载与包元数据缓存")
        case .dotnet: L("NuGet HTTP 下载与全局包缓存")
        case .zig: L("Zig 全局编译缓存")
        case .packageManager: L("Homebrew、mise 与 asdf 安装包下载缓存")
        }
    }
}

/// 单条扫描到的编程语言可重建缓存条目。
struct DevCacheItem: Identifiable, Equatable, Sendable {
    let id: String
    let ecosystem: DevLanguageEcosystem
    let ruleID: String
    let title: String
    let subtitle: String
    let path: String
    let displayPath: String
    let sizeText: String
    let estimatedBytes: Int64
    let recommendation: CleanerRecommendationLevel

    func toPreviewItem(idPrefix: String = "") -> MolePreviewItem {
        MolePreviewItem(
            id: idPrefix.isEmpty ? id : "\(idPrefix)\(id)",
            section: ecosystem.title,
            title: title,
            path: path,
            sizeText: sizeText,
            estimatedBytes: estimatedBytes
        )
    }
}

/// 按编程语言聚合后的缓存摘要。
struct DevCacheEcosystemSummary: Identifiable, Equatable, Sendable {
    var id: DevLanguageEcosystem { ecosystem }
    let ecosystem: DevLanguageEcosystem
    let items: [DevCacheItem]
    let totalBytes: Int64
    let recommendedBytes: Int64
}

/// 并发原生的编程语言与开发工具链缓存扫描引擎：
/// - 仅定位可安全重建的下载/索引/编译缓存，绝不涉及编译器工具链、可执行文件、配置或虚拟环境。
/// - 基于 POSIX `open` / `fdopendir` / `fstatat` 双层并发测算目录磁盘占用，百毫秒级出结果。
enum DevCacheScanner {
    private enum PathSource: Sendable {
        case home(String)
        case xdgCache(String)
        case macCaches(String)
        case envExact(String)
        case envSubpath(String, String)
        case envSearchPaths(String, String)
    }

    private struct DevCacheRule: Sendable {
        let id: String
        let ecosystem: DevLanguageEcosystem
        let title: String
        let subtitle: String
        let recommendation: CleanerRecommendationLevel
        let sources: [PathSource]
    }

    private struct CandidateTarget: Sendable {
        let rule: DevCacheRule
        let standardizedPath: String
        let canonicalKey: String
    }

    private final class ProgressThrottle: @unchecked Sendable {
        private let lock = NSLock()
        private var cumulativeBytes: Int64 = 0
        private var lastEmit: CFAbsoluteTime = 0
        private let handler: @Sendable (String, Int64) -> Void

        init(handler: @escaping @Sendable (String, Int64) -> Void) {
            self.handler = handler
        }

        func record(title: String, bytes: Int64, force: Bool = false) {
            var shouldEmit = false
            var total: Int64 = 0
            lock.lock()
            cumulativeBytes += max(0, bytes)
            total = cumulativeBytes
            let now = CFAbsoluteTimeGetCurrent()
            if force || (now - lastEmit >= 0.05) {
                lastEmit = now
                shouldEmit = true
            }
            lock.unlock()

            if shouldEmit {
                handler(title, total)
            }
        }
    }

    private static let allRules: [DevCacheRule] = [
        // MARK: Rust
        DevCacheRule(
            id: "rust.cargo.registry.cache",
            ecosystem: .rust,
            title: L("Cargo 注册表压缩包缓存"),
            subtitle: L("已下载的 .crate 压缩包，删除后编译时按需重新拉取"),
            recommendation: .recommended,
            sources: [.envSubpath("CARGO_HOME", "registry/cache"), .home(".cargo/registry/cache")]
        ),
        DevCacheRule(
            id: "rust.cargo.registry.index",
            ecosystem: .rust,
            title: L("Cargo 注册表索引缓存"),
            subtitle: L("crates.io 索引快照，执行 cargo 命令时会自动重建"),
            recommendation: .recommended,
            sources: [.envSubpath("CARGO_HOME", "registry/index"), .home(".cargo/registry/index")]
        ),
        DevCacheRule(
            id: "rust.cargo.registry.src",
            ecosystem: .rust,
            title: L("Cargo 已解压依赖源码"),
            subtitle: L("已解压的 crate 源码目录，离线查阅或重新编译需再次解压"),
            recommendation: .optional,
            sources: [.envSubpath("CARGO_HOME", "registry/src"), .home(".cargo/registry/src")]
        ),
        DevCacheRule(
            id: "rust.cargo.git.db",
            ecosystem: .rust,
            title: L("Cargo Git 依赖镜像库"),
            subtitle: L("Git 源依赖的裸仓库缓存，删除后需重新克隆"),
            recommendation: .optional,
            sources: [.envSubpath("CARGO_HOME", "git/db"), .home(".cargo/git/db")]
        ),
        DevCacheRule(
            id: "rust.cargo.git.checkouts",
            ecosystem: .rust,
            title: L("Cargo Git 依赖检出源码"),
            subtitle: L("Git 依赖检出的工作区副本，按需从镜像重新检出"),
            recommendation: .optional,
            sources: [.envSubpath("CARGO_HOME", "git/checkouts"), .home(".cargo/git/checkouts")]
        ),
        DevCacheRule(
            id: "rust.rustup.downloads",
            ecosystem: .rust,
            title: L("Rustup 下载缓存"),
            subtitle: L("安装与更新工具链遗留的安装包缓存，可安全删除"),
            recommendation: .recommended,
            sources: [.envSubpath("RUSTUP_HOME", "downloads"), .home(".rustup/downloads")]
        ),
        DevCacheRule(
            id: "rust.rustup.tmp",
            ecosystem: .rust,
            title: L("Rustup 临时目录"),
            subtitle: L("Rustup 下载或解包过程的临时文件"),
            recommendation: .recommended,
            sources: [.envSubpath("RUSTUP_HOME", "tmp"), .home(".rustup/tmp")]
        ),
        DevCacheRule(
            id: "rust.sccache",
            ecosystem: .rust,
            title: L("sccache 编译缓存"),
            subtitle: L("Rust / C++ 共享编译结果缓存，删除后仅首次编译稍慢"),
            recommendation: .recommended,
            sources: [
                .envExact("SCCACHE_DIR"),
                .macCaches("Mozilla.sccache"),
                .xdgCache("sccache"),
            ]
        ),

        // MARK: Go
        DevCacheRule(
            id: "go.build.cache",
            ecosystem: .go,
            title: L("Go 编译缓存 (go-build)"),
            subtitle: L("Go 增量编译对象缓存，删除后可自动重建"),
            recommendation: .recommended,
            sources: [.envExact("GOCACHE"), .macCaches("go-build"), .xdgCache("go-build")]
        ),
        DevCacheRule(
            id: "go.mod.cache",
            ecosystem: .go,
            title: L("Go 模块缓存 (go/pkg/mod)"),
            subtitle: L("已拉取的 Go 第三方模块只读缓存，删除后构建时重新下载"),
            recommendation: .optional,
            sources: [
                .envExact("GOMODCACHE"),
                .envSearchPaths("GOPATH", "pkg/mod"),
                .home("go/pkg/mod"),
            ]
        ),
        DevCacheRule(
            id: "go.golangci-lint",
            ecosystem: .go,
            title: L("golangci-lint 缓存"),
            subtitle: L("Go 静态检查增量缓存，可安全清理"),
            recommendation: .recommended,
            sources: [.macCaches("golangci-lint"), .xdgCache("golangci-lint")]
        ),
        DevCacheRule(
            id: "go.gopls",
            ecosystem: .go,
            title: L("gopls 语言服务缓存"),
            subtitle: L("Go IDE 语义索引缓存，打开项目时自动重建"),
            recommendation: .recommended,
            sources: [.macCaches("gopls"), .xdgCache("gopls")]
        ),

        // MARK: Node.js
        DevCacheRule(
            id: "node.npm",
            ecosystem: .nodejs,
            title: L("npm 缓存 (~/.npm)"),
            subtitle: L("npm 下载缓存与临时包数据，删除后按需重新拉取"),
            recommendation: .recommended,
            sources: [.envExact("NPM_CONFIG_CACHE"), .home(".npm")]
        ),
        DevCacheRule(
            id: "node.pnpm.store",
            ecosystem: .nodejs,
            title: L("pnpm 全局包存储 (store)"),
            subtitle: L("跨项目硬链接共享的包仓库，删除后安装依赖需重新下载"),
            recommendation: .optional,
            sources: [
                .envExact("PNPM_STORE_PATH"),
                .home("Library/pnpm/store"),
                .home(".local/share/pnpm/store"),
                .home(".pnpm-store"),
            ]
        ),
        DevCacheRule(
            id: "node.pnpm.cache",
            ecosystem: .nodejs,
            title: L("pnpm 元数据与 dlx 缓存"),
            subtitle: L("pnpm 元数据及临时运行包缓存，可安全清理"),
            recommendation: .recommended,
            sources: [.macCaches("pnpm"), .xdgCache("pnpm")]
        ),
        DevCacheRule(
            id: "node.yarn",
            ecosystem: .nodejs,
            title: L("Yarn 缓存"),
            subtitle: L("Yarn 下载压缩包与索引缓存，删除后可重新下载"),
            recommendation: .recommended,
            sources: [
                .envExact("YARN_CACHE_FOLDER"),
                .macCaches("Yarn"),
                .home(".yarn/cache"),
                .xdgCache("yarn"),
            ]
        ),
        DevCacheRule(
            id: "node.bun",
            ecosystem: .nodejs,
            title: L("Bun 安装包缓存"),
            subtitle: L("Bun 包管理器全局下载缓存（保留可执行文件）"),
            recommendation: .recommended,
            sources: [.envSubpath("BUN_INSTALL", "install/cache"), .home(".bun/install/cache")]
        ),
        DevCacheRule(
            id: "node.deno",
            ecosystem: .nodejs,
            title: L("Deno 缓存"),
            subtitle: L("Deno 远程依赖与编译字节码缓存，运行脚本时自动拉取"),
            recommendation: .recommended,
            sources: [.envExact("DENO_DIR"), .macCaches("deno"), .xdgCache("deno")]
        ),
        DevCacheRule(
            id: "node.node-gyp",
            ecosystem: .nodejs,
            title: L("node-gyp 编译头文件缓存"),
            subtitle: L("原生 C/C++ 插件编译使用的 Node 头文件缓存"),
            recommendation: .recommended,
            sources: [.macCaches("node-gyp"), .xdgCache("node-gyp")]
        ),
        DevCacheRule(
            id: "node.typescript",
            ecosystem: .nodejs,
            title: L("TypeScript 缓存"),
            subtitle: L("tsc 与自动类型获取临时缓存，可安全清理"),
            recommendation: .recommended,
            sources: [.macCaches("typescript"), .xdgCache("typescript")]
        ),
        DevCacheRule(
            id: "node.electron",
            ecosystem: .nodejs,
            title: L("Electron 与打包缓存"),
            subtitle: L("Electron 二进制及 electron-builder 下载缓存"),
            recommendation: .recommended,
            sources: [.macCaches("electron"), .macCaches("electron-builder")]
        ),
        DevCacheRule(
            id: "node.corepack-turbo",
            ecosystem: .nodejs,
            title: L("Corepack / Turborepo 缓存"),
            subtitle: L("Corepack 包管理器垫片与 Turborepo 本地任务缓存"),
            recommendation: .recommended,
            sources: [.macCaches("node/corepack"), .xdgCache("turbo")]
        ),
        DevCacheRule(
            id: "node.playwright",
            ecosystem: .nodejs,
            title: L("Playwright 浏览器内核缓存"),
            subtitle: L("自动化测试下载的浏览器二进制，体积较大需按需重下"),
            recommendation: .optional,
            sources: [
                .envExact("PLAYWRIGHT_BROWSERS_PATH"),
                .macCaches("ms-playwright"),
                .xdgCache("ms-playwright"),
            ]
        ),
        DevCacheRule(
            id: "node.cypress",
            ecosystem: .nodejs,
            title: L("Cypress 测试框架缓存"),
            subtitle: L("Cypress 客户端二进制缓存，删除后运行测试时重下"),
            recommendation: .optional,
            sources: [
                .envExact("CYPRESS_CACHE_FOLDER"),
                .macCaches("Cypress"),
                .xdgCache("Cypress"),
            ]
        ),

        // MARK: Python
        DevCacheRule(
            id: "python.pip",
            ecosystem: .python,
            title: L("pip 下载与 Wheel 缓存"),
            subtitle: L("pip 安装包下载与本地构建缓存，可安全清理"),
            recommendation: .recommended,
            sources: [.envExact("PIP_CACHE_DIR"), .macCaches("pip"), .xdgCache("pip")]
        ),
        DevCacheRule(
            id: "python.uv",
            ecosystem: .python,
            title: L("uv 包与解析缓存"),
            subtitle: L("uv 依赖解析及 wheel 缓存，删除后自动重建"),
            recommendation: .recommended,
            sources: [.envExact("UV_CACHE_DIR"), .xdgCache("uv"), .macCaches("uv")]
        ),
        DevCacheRule(
            id: "python.poetry",
            ecosystem: .python,
            title: L("Poetry 下载与构件缓存"),
            subtitle: L("仅清理 cache 与 artifacts，保留现有虚拟环境"),
            recommendation: .recommended,
            sources: [
                .macCaches("pypoetry/cache"),
                .macCaches("pypoetry/artifacts"),
                .xdgCache("pypoetry/cache"),
            ]
        ),
        DevCacheRule(
            id: "python.pdm",
            ecosystem: .python,
            title: L("PDM 包缓存"),
            subtitle: L("PDM 包管理器缓存，删除后可重新拉取"),
            recommendation: .recommended,
            sources: [.macCaches("pdm"), .xdgCache("pdm")]
        ),
        DevCacheRule(
            id: "python.pipenv",
            ecosystem: .python,
            title: L("Pipenv 缓存"),
            subtitle: L("Pipenv 包索引与 wheel 缓存"),
            recommendation: .recommended,
            sources: [.macCaches("pipenv"), .xdgCache("pipenv")]
        ),
        DevCacheRule(
            id: "python.ruff",
            ecosystem: .python,
            title: L("Ruff 检查缓存"),
            subtitle: L("Ruff 静态分析与格式化缓存，可安全删除"),
            recommendation: .recommended,
            sources: [.macCaches("ruff"), .xdgCache("ruff")]
        ),
        DevCacheRule(
            id: "python.mypy",
            ecosystem: .python,
            title: L("Mypy 类型检查缓存"),
            subtitle: L("Mypy 增量类型推断缓存，可安全删除"),
            recommendation: .recommended,
            sources: [.macCaches("mypy"), .xdgCache("mypy")]
        ),
        DevCacheRule(
            id: "python.pre-commit",
            ecosystem: .python,
            title: L("pre-commit 钩子环境缓存"),
            subtitle: L("Git 提交钩子工具镜像，下次触发提交时自动重建"),
            recommendation: .recommended,
            sources: [.macCaches("pre-commit"), .xdgCache("pre-commit")]
        ),
        DevCacheRule(
            id: "python.conda.pkgs",
            ecosystem: .python,
            title: L("Conda / Mamba 包下载缓存 (pkgs)"),
            subtitle: L("已下载的 Conda 压缩包缓存（保留 envs 已创建环境）"),
            recommendation: .optional,
            sources: [
                .home("miniconda3/pkgs"),
                .home("anaconda3/pkgs"),
                .home("miniforge3/pkgs"),
                .home("mambaforge/pkgs"),
                .home("opt/anaconda3/pkgs"),
                .home("opt/miniconda3/pkgs"),
                .home(".conda/pkgs"),
            ]
        ),

        // MARK: Swift / Xcode
        DevCacheRule(
            id: "swift.swiftpm",
            ecosystem: .swift,
            title: L("Swift Package Manager 缓存"),
            subtitle: L("SwiftPM 全局依赖仓库与清单缓存，编译时按需拉取"),
            recommendation: .recommended,
            sources: [.macCaches("org.swift.swiftpm"), .xdgCache("swiftpm")]
        ),
        DevCacheRule(
            id: "swift.xcode.derived-data",
            ecosystem: .swift,
            title: L("Xcode 构建产物 (DerivedData)"),
            subtitle: L("Xcode 项目索引与中间编译产物，清理后首次构建需全量重编"),
            recommendation: .optional,
            sources: [.home("Library/Developer/Xcode/DerivedData")]
        ),
        DevCacheRule(
            id: "swift.xcode.caches",
            ecosystem: .swift,
            title: L("Xcode 内部缓存"),
            subtitle: L("Xcode 应用内部缓存，可安全重建"),
            recommendation: .recommended,
            sources: [.macCaches("com.apple.dt.Xcode")]
        ),
        DevCacheRule(
            id: "swift.xcode.device-logs",
            ecosystem: .swift,
            title: L("Xcode 真机调试崩溃日志"),
            subtitle: L("iOS 设备历史崩溃与调试日志，可安全清理"),
            recommendation: .recommended,
            sources: [.home("Library/Developer/Xcode/iOS Device Logs")]
        ),
        DevCacheRule(
            id: "swift.coresimulator.caches",
            ecosystem: .swift,
            title: L("CoreSimulator 模拟器缓存"),
            subtitle: L("iOS / watchOS 模拟器运行时 dyld 共享缓存"),
            recommendation: .recommended,
            sources: [.home("Library/Developer/CoreSimulator/Caches")]
        ),
        DevCacheRule(
            id: "swift.cocoapods",
            ecosystem: .swift,
            title: L("CocoaPods 缓存"),
            subtitle: L("CocoaPods Spec 索引与下载 Pod 包缓存"),
            recommendation: .recommended,
            sources: [.macCaches("CocoaPods")]
        ),
        DevCacheRule(
            id: "swift.carthage",
            ecosystem: .swift,
            title: L("Carthage 缓存"),
            subtitle: L("Carthage 下载与预编译二进制缓存"),
            recommendation: .recommended,
            sources: [.macCaches("org.carthage.CarthageKit")]
        ),

        // MARK: Java / JVM
        DevCacheRule(
            id: "jvm.gradle.caches",
            ecosystem: .jvm,
            title: L("Gradle 依赖与构建缓存"),
            subtitle: L("Gradle 下载依赖与任务缓存，删除后重新构建需再拉取"),
            recommendation: .optional,
            sources: [.envSubpath("GRADLE_USER_HOME", "caches"), .home(".gradle/caches")]
        ),
        DevCacheRule(
            id: "jvm.gradle.daemon",
            ecosystem: .jvm,
            title: L("Gradle 守护进程日志"),
            subtitle: L("Gradle 后台守护进程历史日志与注册状态，可安全清理"),
            recommendation: .recommended,
            sources: [.envSubpath("GRADLE_USER_HOME", "daemon"), .home(".gradle/daemon")]
        ),
        DevCacheRule(
            id: "jvm.maven.repository",
            ecosystem: .jvm,
            title: L("Maven 本地依赖仓库 (~/.m2)"),
            subtitle: L("Maven 下载的 JAR 依赖仓库，删除后需重新下载"),
            recommendation: .optional,
            sources: [.home(".m2/repository")]
        ),
        DevCacheRule(
            id: "jvm.coursier",
            ecosystem: .jvm,
            title: L("Coursier (Scala) 依赖缓存"),
            subtitle: L("Scala / Metals / Bloop 下载的构件缓存"),
            recommendation: .optional,
            sources: [.macCaches("Coursier"), .xdgCache("coursier")]
        ),
        DevCacheRule(
            id: "jvm.ivy-sbt",
            ecosystem: .jvm,
            title: L("Ivy2 与 sbt 依赖缓存"),
            subtitle: L("Ivy2 本地缓存目录，删除后按需重新下载"),
            recommendation: .optional,
            sources: [.home(".ivy2/cache"), .home(".sbt/boot")]
        ),
        DevCacheRule(
            id: "jvm.jetbrains",
            ecosystem: .jvm,
            title: L("JetBrains IDE 索引与系统缓存"),
            subtitle: L("IntelliJ IDEA、GoLand、PyCharm 等索引缓存（保留配置）"),
            recommendation: .recommended,
            sources: [.macCaches("JetBrains")]
        ),

        // MARK: Flutter / Dart
        DevCacheRule(
            id: "flutter.pub-cache",
            ecosystem: .flutter,
            title: L("Dart / Flutter Pub 包缓存"),
            subtitle: L("已下载的 Flutter 与 Dart 第三方包，删除后运行 pub get 重下"),
            recommendation: .optional,
            sources: [.envExact("PUB_CACHE"), .home(".pub-cache")]
        ),
        DevCacheRule(
            id: "flutter.dart-server",
            ecosystem: .flutter,
            title: L("Dart 分析服务缓存"),
            subtitle: L("Dart Analysis Server 语义索引与日志缓存，自动重建"),
            recommendation: .recommended,
            sources: [.home(".dartServer"), .macCaches("dart")]
        ),

        // MARK: C / C++
        DevCacheRule(
            id: "cpp.clang",
            ecosystem: .cpp,
            title: L("Clang 模块编译缓存"),
            subtitle: L("Clang / Swift 共享预编译模块缓存，可安全清理"),
            recommendation: .recommended,
            sources: [.macCaches("clang"), .xdgCache("clang")]
        ),
        DevCacheRule(
            id: "cpp.ccache",
            ecosystem: .cpp,
            title: L("ccache C/C++ 编译缓存"),
            subtitle: L("C/C++ 增量编译对象缓存，可按需自动重建"),
            recommendation: .recommended,
            sources: [.envExact("CCACHE_DIR"), .macCaches("ccache"), .xdgCache("ccache")]
        ),
        DevCacheRule(
            id: "cpp.bazel",
            ecosystem: .cpp,
            title: L("Bazel 本地磁盘缓存"),
            subtitle: L("Bazel 构建产物的用户级磁盘缓存，清除后首次构建变慢"),
            recommendation: .optional,
            sources: [.macCaches("bazel"), .xdgCache("bazel")]
        ),
        DevCacheRule(
            id: "cpp.vcpkg",
            ecosystem: .cpp,
            title: L("vcpkg 二进制缓存"),
            subtitle: L("vcpkg 编译生成的预构建归档包缓存"),
            recommendation: .optional,
            sources: [.macCaches("vcpkg"), .xdgCache("vcpkg")]
        ),
        DevCacheRule(
            id: "cpp.conan",
            ecosystem: .cpp,
            title: L("Conan C++ 包缓存"),
            subtitle: L("Conan 下载的 C/C++ 源码与二进制包缓存"),
            recommendation: .optional,
            sources: [.home(".conan2/p"), .home(".conan/data")]
        ),

        // MARK: Ruby
        DevCacheRule(
            id: "ruby.bundler",
            ecosystem: .ruby,
            title: L("Bundler 缓存"),
            subtitle: L("Bundler 下载的 gem 归档文件缓存"),
            recommendation: .recommended,
            sources: [.home(".bundle/cache")]
        ),
        DevCacheRule(
            id: "ruby.rubygems",
            ecosystem: .ruby,
            title: L("RubyGems 下载缓存"),
            subtitle: L("RubyGems 索引及下载缓存"),
            recommendation: .recommended,
            sources: [.home(".gem/cache"), .home(".local/share/gem/cache")]
        ),

        // MARK: PHP
        DevCacheRule(
            id: "php.composer",
            ecosystem: .php,
            title: L("Composer 缓存"),
            subtitle: L("PHP Composer 包归档与 VCS 镜像缓存，可安全清理"),
            recommendation: .recommended,
            sources: [
                .envExact("COMPOSER_CACHE_DIR"),
                .macCaches("composer"),
                .xdgCache("composer"),
                .home(".composer/cache"),
            ]
        ),

        // MARK: .NET
        DevCacheRule(
            id: "dotnet.nuget.http",
            ecosystem: .dotnet,
            title: L("NuGet HTTP 下载缓存"),
            subtitle: L("NuGet 包源索引与 HTTP 响应缓存，可安全清理"),
            recommendation: .recommended,
            sources: [
                .home(".nuget/http-cache"),
                .home(".nuget/v3-cache"),
                .home(".local/share/NuGet/http-cache"),
                .home(".local/share/NuGet/v3-cache"),
            ]
        ),
        DevCacheRule(
            id: "dotnet.nuget.packages",
            ecosystem: .dotnet,
            title: L("NuGet 全局包缓存"),
            subtitle: L("已还原的 .NET NuGet 包，删除后 dotnet restore 需重下"),
            recommendation: .optional,
            sources: [.envExact("NUGET_PACKAGES"), .home(".nuget/packages")]
        ),

        // MARK: Zig
        DevCacheRule(
            id: "zig.global-cache",
            ecosystem: .zig,
            title: L("Zig 全局编译缓存"),
            subtitle: L("Zig 全局构建对象与依赖缓存，下次编译时重建"),
            recommendation: .recommended,
            sources: [.envExact("ZIG_GLOBAL_CACHE_DIR"), .xdgCache("zig"), .macCaches("zig")]
        ),

        // MARK: Homebrew / CLI
        DevCacheRule(
            id: "pkg.homebrew",
            ecosystem: .packageManager,
            title: L("Homebrew 下载缓存"),
            subtitle: L("已安装或旧版本公式/Cask 安装包，可安全删除"),
            recommendation: .recommended,
            sources: [.envExact("HOMEBREW_CACHE"), .macCaches("Homebrew")]
        ),
        DevCacheRule(
            id: "pkg.mise",
            ecosystem: .packageManager,
            title: L("mise 运行时下载缓存"),
            subtitle: L("mise 远程索引及下载缓存（保留已安装版本）"),
            recommendation: .recommended,
            sources: [.macCaches("mise"), .xdgCache("mise")]
        ),
        DevCacheRule(
            id: "pkg.asdf",
            ecosystem: .packageManager,
            title: L("asdf 下载安装包缓存"),
            subtitle: L("asdf 安装工具链后遗留的源码压缩包（保留已安装版本）"),
            recommendation: .recommended,
            sources: [.home(".asdf/downloads")]
        ),
    ]

    static func scan(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        whitelistPatterns: [String] = [],
        onProgress: @escaping @Sendable (String, Int64) -> Void = { _, _ in }
    ) async -> [DevCacheItem] {
        let candidates = resolveCandidates(
            homeDirectory: homeDirectory,
            environment: environment,
            whitelistPatterns: whitelistPatterns
        )
        guard !candidates.isEmpty else {
            onProgress("", 0)
            return []
        }

        let progress = ProgressThrottle(handler: onProgress)
        let maxConcurrency = min(10, max(4, ProcessInfo.processInfo.activeProcessorCount))

        let scanned = await withTaskGroup(of: DevCacheItem?.self, returning: [DevCacheItem].self) { group in
            var index = 0
            var items: [DevCacheItem] = []

            func enqueue(_ candidate: CandidateTarget) {
                group.addTask(priority: .userInitiated) {
                    guard !Task.isCancelled else { return nil }
                    let bytes = await FastDirectorySizer.directorySize(path: candidate.standardizedPath)
                    guard !Task.isCancelled, bytes > 0 else { return nil }
                    progress.record(title: candidate.rule.title, bytes: bytes)
                    let display = MoleModuleParsers.abbreviateHomePath(
                        candidate.standardizedPath,
                        homeDirectory: homeDirectory
                    )
                    return DevCacheItem(
                        id: candidate.standardizedPath,
                        ecosystem: candidate.rule.ecosystem,
                        ruleID: candidate.rule.id,
                        title: candidate.rule.title,
                        subtitle: candidate.rule.subtitle,
                        path: candidate.standardizedPath,
                        displayPath: display,
                        sizeText: CleanerByteFormatter.format(bytes),
                        estimatedBytes: bytes,
                        recommendation: candidate.rule.recommendation
                    )
                }
            }

            while index < min(maxConcurrency, candidates.count) {
                if Task.isCancelled { break }
                enqueue(candidates[index])
                index += 1
            }

            while let result = await group.next() {
                if let item = result {
                    items.append(item)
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

            return items
        }

        let totalBytes = scanned.reduce(Int64(0)) { $0 + max(0, $1.estimatedBytes) }
        onProgress("", totalBytes)

        return scanned.sorted { lhs, rhs in
            if lhs.estimatedBytes != rhs.estimatedBytes {
                return lhs.estimatedBytes > rhs.estimatedBytes
            }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
    }

    static func summarizeByEcosystem(_ items: [DevCacheItem]) -> [DevCacheEcosystemSummary] {
        var grouped: [DevLanguageEcosystem: [DevCacheItem]] = [:]
        for item in items {
            grouped[item.ecosystem, default: []].append(item)
        }
        return grouped.map { ecosystem, groupItems in
            let sorted = groupItems.sorted { lhs, rhs in
                if lhs.estimatedBytes != rhs.estimatedBytes {
                    return lhs.estimatedBytes > rhs.estimatedBytes
                }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
            let total = sorted.reduce(Int64(0)) { $0 + max(0, $1.estimatedBytes) }
            let recommended = sorted.reduce(Int64(0)) { sum, item in
                item.recommendation == .recommended ? sum + max(0, item.estimatedBytes) : sum
            }
            return DevCacheEcosystemSummary(
                ecosystem: ecosystem,
                items: sorted,
                totalBytes: total,
                recommendedBytes: recommended
            )
        }
        .sorted { lhs, rhs in
            if lhs.totalBytes != rhs.totalBytes {
                return lhs.totalBytes > rhs.totalBytes
            }
            return lhs.ecosystem.title < rhs.ecosystem.title
        }
    }

    // MARK: - 候选路径展开、安全校验与去重

    private static func resolveCandidates(
        homeDirectory: URL,
        environment: [String: String],
        whitelistPatterns: [String]
    ) -> [CandidateTarget] {
        let homePath = CleanerByteCalculator.standardizedPath(homeDirectory.path)
        var seenCanonical: Set<String> = []
        var result: [CandidateTarget] = []

        for rule in allRules {
            for source in rule.sources {
                for raw in expandSource(source, homePath: homePath, homeDirectory: homeDirectory, environment: environment) {
                    let std = CleanerByteCalculator.standardizedPath(raw)
                    var st = stat()
                    guard Darwin.lstat(std, &st) == 0,
                          (st.st_mode & S_IFMT) != S_IFLNK
                    else { continue }

                    guard MoleSelectedPathGuard.isSafeSelectedPath(std, homeDirectory: homeDirectory) else {
                        continue
                    }

                    if whitelistPatterns.contains(where: {
                        MoleWhitelistStore.matches(path: std, pattern: $0, homeDirectory: homeDirectory)
                    }) {
                        continue
                    }

                    let key = canonicalPathKey(std)
                    guard seenCanonical.insert(key).inserted else { continue }

                    result.append(CandidateTarget(
                        rule: rule,
                        standardizedPath: std,
                        canonicalKey: key
                    ))
                }
            }
        }

        return result
    }

    private static func expandSource(
        _ source: PathSource,
        homePath: String,
        homeDirectory: URL,
        environment: [String: String]
    ) -> [String] {
        func expandedEnv(_ key: String) -> String? {
            guard let raw = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty
            else { return nil }
            let expanded = MoleModuleParsers.expandHomePath(raw, homeDirectory: homeDirectory)
            return expanded.hasPrefix("/") ? expanded : nil
        }

        switch source {
        case .home(let rel):
            return ["\(homePath)/\(rel)"]
        case .xdgCache(let rel):
            var list: [String] = []
            if let xdg = expandedEnv("XDG_CACHE_HOME") {
                list.append("\(xdg)/\(rel)")
            }
            list.append("\(homePath)/.cache/\(rel)")
            return list
        case .macCaches(let rel):
            return ["\(homePath)/Library/Caches/\(rel)"]
        case .envExact(let key):
            return expandedEnv(key).map { [$0] } ?? []
        case .envSubpath(let key, let rel):
            return expandedEnv(key).map { ["\($0)/\(rel)"] } ?? []
        case .envSearchPaths(let key, let rel):
            guard let raw = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty
            else { return [] }
            return raw.split(separator: ":").compactMap { part in
                let trimmed = String(part).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }
                let base = MoleModuleParsers.expandHomePath(trimmed, homeDirectory: homeDirectory)
                guard base.hasPrefix("/") else { return nil }
                return "\(base)/\(rel)"
            }
        }
    }

    private static func canonicalPathKey(_ standardizedPath: String) -> String {
        if let realPtr = Darwin.realpath(standardizedPath, nil) {
            let resolved = String(cString: realPtr)
            Darwin.free(realPtr)
            return CleanerByteCalculator.standardizedPath(resolved)
        }
        return standardizedPath
    }

}

/// 高并发无锁（除计数外）POSIX 目录体积与活跃度测算器：零 Foundation URL 分配，跳过符号链接。
enum FastDirectorySizer {
    static func directorySize(path: String) async -> Int64 {
        var st = stat()
        guard Darwin.lstat(path, &st) == 0 else { return 0 }
        let fileType = st.st_mode & S_IFMT
        if fileType == S_IFLNK { return 0 }
        if fileType != S_IFDIR {
            return physicalOrLogicalSize(statBuf: st)
        }
        return await directorySizeConcurrent(path: path, depth: 0)
    }

    static func latestModificationDate(at path: String, maxDepth: Int = 2) -> Date? {
        var rootStat = stat()
        guard Darwin.lstat(path, &rootStat) == 0 else { return nil }
        var latest = modificationDate(from: rootStat)
        guard (rootStat.st_mode & S_IFMT) == S_IFDIR, maxDepth > 0 else {
            return latest
        }

        let priorityNames: [String] = ["debug", "release", "desktop", "mobile", ".fingerprint", "incremental", "deps"]
        var frontier: [(path: String, depth: Int)] = [(path, 0)]

        while let current = frontier.popLast() {
            let fd = Darwin.open(current.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard fd >= 0 else { continue }
            guard let dir = Darwin.fdopendir(fd) else {
                Darwin.close(fd)
                continue
            }

            var subdirs: [String] = []
            var inspected = 0
            while let entry = Darwin.readdir(dir) {
                let name = withUnsafePointer(to: &entry.pointee.d_name) { ptr -> String in
                    ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
                }
                if name == "." || name == ".." || name.isEmpty { continue }

                let dType = Int32(entry.pointee.d_type)
                if dType == DT_LNK { continue }

                inspected += 1
                if inspected <= 48 || priorityNames.contains(name) {
                    var childStat = stat()
                    if Darwin.fstatat(fd, name, &childStat, AT_SYMLINK_NOFOLLOW) == 0 {
                        let kind = childStat.st_mode & S_IFMT
                        if kind != S_IFLNK {
                            let childDate = modificationDate(from: childStat)
                            if childDate > latest {
                                latest = childDate
                            }
                            if kind == S_IFDIR && current.depth < maxDepth {
                                subdirs.append(name)
                            }
                        }
                    }
                } else if dType == DT_DIR && current.depth < maxDepth {
                    subdirs.append(name)
                }
            }
            Darwin.closedir(dir)

            if current.depth < maxDepth && !subdirs.isEmpty {
                let prioritized = subdirs.sorted { lhs, rhs in
                    let lPri = priorityNames.contains(lhs)
                    let rPri = priorityNames.contains(rhs)
                    if lPri != rPri { return lPri && !rPri }
                    return lhs < rhs
                }
                for name in prioritized.prefix(16) {
                    frontier.append(("\(current.path)/\(name)", current.depth + 1))
                }
            }
        }

        return latest
    }

    private static func modificationDate(from st: stat) -> Date {
        let secs = TimeInterval(st.st_mtimespec.tv_sec)
        let nanos = TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000
        return Date(timeIntervalSince1970: secs + nanos)
    }

    private static func physicalOrLogicalSize(statBuf: stat) -> Int64 {
        if statBuf.st_blocks > 0 {
            return Int64(statBuf.st_blocks) * 512
        }
        return Int64(max(0, statBuf.st_size))
    }

    private static func scanDirectoryEntries(path: String) -> (fileBytes: Int64, subdirs: [String]) {
        if Task.isCancelled { return (0, []) }
        let fd = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { return (0, []) }
        guard let dir = Darwin.fdopendir(fd) else {
            Darwin.close(fd)
            return (0, [])
        }

        var fileBytes: Int64 = 0
        var subdirs: [String] = []

        while let entry = Darwin.readdir(dir) {
            if Task.isCancelled { break }
            let name = withUnsafePointer(to: &entry.pointee.d_name) { ptr -> String in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." || name.isEmpty { continue }

            let dType = Int32(entry.pointee.d_type)
            if dType == DT_LNK {
                continue
            } else if dType == DT_DIR {
                subdirs.append(name)
            } else {
                var childStat = stat()
                if Darwin.fstatat(fd, name, &childStat, AT_SYMLINK_NOFOLLOW) == 0 {
                    let kind = childStat.st_mode & S_IFMT
                    if kind == S_IFDIR {
                        subdirs.append(name)
                    } else if kind != S_IFLNK {
                        fileBytes += physicalOrLogicalSize(statBuf: childStat)
                    }
                }
            }
        }

        Darwin.closedir(dir)
        return (fileBytes, subdirs)
    }

    private static func directorySizeConcurrent(path: String, depth: Int) async -> Int64 {
        let (totalBytes, subdirs) = scanDirectoryEntries(path: path)
        if Task.isCancelled || subdirs.isEmpty {
            return totalBytes
        }

        if depth <= 1 && subdirs.count >= 2 {
            let workerLimit = depth == 0
                ? min(8, max(4, ProcessInfo.processInfo.activeProcessorCount))
                : min(6, max(2, ProcessInfo.processInfo.activeProcessorCount / 2))
            let childrenBytes = await withTaskGroup(of: Int64.self, returning: Int64.self) { group in
                var index = 0
                var sum: Int64 = 0

                func enqueue(_ childPath: String) {
                    group.addTask(priority: .userInitiated) {
                        if depth == 0 {
                            return await directorySizeConcurrent(path: childPath, depth: 1)
                        }
                        return directorySizeSync(path: childPath)
                    }
                }

                while index < min(workerLimit, subdirs.count) {
                    if Task.isCancelled { break }
                    enqueue("\(path)/\(subdirs[index])")
                    index += 1
                }

                while let partial = await group.next() {
                    sum += partial
                    if Task.isCancelled {
                        group.cancelAll()
                        break
                    }
                    if index < subdirs.count {
                        enqueue("\(path)/\(subdirs[index])")
                        index += 1
                    }
                }
                return sum
            }
            return totalBytes + childrenBytes
        } else {
            var sum = totalBytes
            for name in subdirs {
                if Task.isCancelled { break }
                let childPath = "\(path)/\(name)"
                if depth == 0 {
                    sum += await directorySizeConcurrent(path: childPath, depth: 1)
                } else {
                    sum += directorySizeSync(path: childPath)
                }
            }
            return sum
        }
    }

    private static func directorySizeSync(path: String) -> Int64 {
        let (totalBytes, subdirs) = scanDirectoryEntries(path: path)
        var sum = totalBytes
        for name in subdirs {
            if Task.isCancelled { break }
            sum += directorySizeSync(path: "\(path)/\(name)")
        }
        return sum
    }
}
