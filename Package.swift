// swift-tools-version:6.0
// SPDX-License-Identifier: MIT

import PackageDescription

let package = Package(
    name: "PrismKit",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "CSherpaOnnxABI",
            path: "Sources/CSherpaOnnxABI",
            publicHeadersPath: "include"
        ),
        .executableTarget(
            name: "PrismKit",
            dependencies: ["CSherpaOnnxABI"],
            path: "Sources/PrismKit",
            exclude: [],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("CoreLocation"),
                .linkedFramework("CoreWLAN"),
                .linkedFramework("FinderSync"),
                .linkedFramework("IOBluetooth"),
                .linkedFramework("IOKit"),
                .linkedFramework("IOSurface"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("Speech"),
                .linkedFramework("SystemConfiguration"),
            ]
        ),
        .testTarget(
            name: "PrismKitTests",
            dependencies: ["PrismKit"],
            path: "Tests/PrismKitTests"
        ),
    ],
    // 事件拦截在独立线程上运行，和界面线程共享状态时用锁保护；
    // 暂时使用 Swift 5 语言模式，避免严格并发检查对 AppKit 回调代码的大量误报。
    swiftLanguageModes: [.v5]
)
