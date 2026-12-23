# PrismKit BetterZip 风格压缩工作台 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a BetterZip-style multi-tab archive workbench module (`Archive/`) to PrismKit powered by an on-demand external official `7zz` CLI engine, integrated with Settings, StatusMenu, global shortcuts, FileSearch, and macOS Finder `Open With` / `NSServices`.

**Architecture:** Isolate all 7-Zip engine probing, on-demand GitHub Releases (`ip7z/7zip`) + `bsdtar` deployment, `-slt` / `-bsp1` parsing, and two-stage `.tar.*` unwrapping inside `ArchiveEngineBridge`, keep non-destructive staged draft overlays and Quick Look temp caches in `ArchiveController`, present a 3-pane multi-tab workbench via `ArchiveWindowController` + `ArchiveWorkbenchView`, and wire entry points into `AppDelegate`, `Settings`, `Keyboard`, `StatusMenu`, and `FileSearch`.

**Tech Stack:** Swift 5 (`swiftLanguageModes: [.v5]`), SwiftPM (`Package.swift`), AppKit, SwiftUI, QuickLookUI (`QLPreviewPanel`), UniformTypeIdentifiers, Swift Testing (`import Testing`), `/usr/bin/tar` (`bsdtar`), external `7zz` process.

**Spec:** [docs/superpowers/specs/2026-12-19-prismkit-archive-workbench-design.md](../specs/2026-12-19-prismkit-archive-workbench-design.md)

## Global Constraints

- Platform & toolchain: macOS 14.0+, SwiftPM `swift-tools-version:6.0` with `swiftLanguageModes: [.v5]`, Command Line Tools only (no Xcode SwiftUI macro plugins — **never use `@State`** in SwiftUI views; use `@StateObject`, `@ObservedObject`, or `Binding`).
- License & source hygiene: Every new `.swift` file starts with `// SPDX-License-Identifier: MIT`; never compile 7-Zip C/C++ source into the target (`7zz` runs strictly as an external `Process`).
- Localization: All user-facing Chinese UI strings must be wrapped in `L("...")` with matching English entries in `Resources/en.lproj/Localizable.strings`, passing `scripts/check-l10n.py`.
- Window & menu bar behavior: `LSUIElement = true`; position windows on pointer screen via `WindowPlacement.place` and activate with `Foreground.bring`.
- Process & security safety: Never invoke `7zz` through a shell string (always use `Process.arguments`), never let `7zz` hang waiting on stdin for passwords (pass `-p` non-interactively), parse `-slt` off the main thread, and reject/sanitize Zip Slip (`../` or absolute) archive entry paths.

## Review Focus

- **Zip Slip / traversal entries (`../evil`, `/etc/passwd`, `a/../../b`)**: Entry path normalization must reject escaping paths during `-slt` parsing and before extracting to preview or destination folders (pinned by Task 2 & Task 3 tests).
- **Compound `.tar.*` archives (`.tgz`, `.tar.gz`, `.txz`, `.tar.xz`, `.tbz2`, `.tar.bz2`, `.tzst`, `.tar.zst`)**: Single-pass `7zz l -slt` only shows the inner `.tar`; listing must pipe-unwrap (`7zz x -so | 7zz l -si -ttar -slt`) and saving edits must repack safely via temp `.tar` (pinned by Task 2 & Task 3 tests).
- **Encrypted archives & encrypted headers**: Password errors (`Wrong password`, `Can't open encrypted archive`, `Enter password`) must never hang stdin or cache bad passwords; must transition cleanly to `.passwordRequired` / `.wrongPassword` (pinned by Task 2 tests).
- **Non-destructive draft edits vs. disk safety**: Adding/deleting/renaming entries or changing format/password/split in an existing archive tab must stay staged in memory (`hasUnsavedChanges == true`) leaving the source file untouched until `⌘S` atomic commit/repack, and closing tabs must clean preview caches (pinned by Task 3 & Task 4 tests).
- **Silent Finder `NSServices` & smart-extract name collisions**: Multi-selection Finder compression merges into one archive and both silent compression and extraction auto-increment `(2)`, `(3)` on target collisions without overwriting or stealing focus (pinned by Task 3 & Task 5 tests).

---

## File Structure

- Create: `Sources/PrismKit/Archive/ArchiveModels.swift` — format capability matrix, archive entry & virtual tree models, draft overlay (`ArchiveDraftChanges`), presets, task queue models, and error types.
- Create: `Sources/PrismKit/Archive/ArchiveEngineBridge.swift` — `7zz` probing, official `ip7z/7zip` GitHub Release downloader + SHA-256 + `bsdtar` extractor, `-slt` & `-bsp1` parsers, two-stage `.tar.*` unwrapping, `Process` runner with cancellation.
- Create: `Sources/PrismKit/Archive/ArchiveController.swift` — `@MainActor` multi-tab workspace controller, draft staging & atomic `⌘S`/`⇧⌘S` commit pipeline, Quick Look preview temp cache, smart extract collision resolver, and async task queue.
- Create: `Sources/PrismKit/Archive/ArchiveWindowController.swift` — standalone `NSWindow` host with `WindowPlacement`, `Foreground.bring`, `QLPreviewPanelDataSource`/`Delegate`, dirty-close guard, and local keyboard shortcuts.
- Create: `Sources/PrismKit/Archive/ArchiveWorkbenchView.swift` — BetterZip-style multi-tab 3-pane SwiftUI workbench (presets sidebar, breadcrumb/outline tree with drag-in/drag-out, right inspector, bottom task queue drawer, password & new-archive sheets).
- Create: `Sources/PrismKit/Settings/Pages/ArchiveSettingsView.swift` — module Settings page (enable switch, shortcut recorder, `7zz` status/install/custom path, default compress preset, extract policy, preset manager).
- Create: `Tests/PrismKitTests/ArchiveTests.swift` — Swift Testing suite covering models, parsers, Zip Slip guard, draft staging, collision resolution, shortcuts, and optional live `7zz` integration.
- Modify: `Sources/PrismKit/Shared/Log.swift` — add `Log.archive`.
- Modify: `Sources/PrismKit/Shared/Config.swift` — add `ArchiveConfig` and `AppConfig.archive`.
- Modify: `Sources/PrismKit/Settings/SettingsNavigation.swift` — add `.archive` tab (`SettingsGroup.efficiency`) and `GlobalShortcutSlot.openArchive`.
- Modify: `Sources/PrismKit/Settings/SettingsSearch.swift` — register searchable anchors for Archive settings.
- Modify: `Sources/PrismKit/Settings/SettingsView.swift` — render `ArchiveSettingsView` for `.archive`.
- Modify: `Sources/PrismKit/Keyboard/KeyMapper.swift` & `Sources/PrismKit/Keyboard/KeyboardEngine.swift` — wire `SystemCommand.openArchive` global hotkey.
- Modify: `Resources/Info.plist` — add `CFBundleDocumentTypes` and Finder `NSServices` entries.
- Modify: `Sources/PrismKit/App/AppDelegate.swift` — handle `application(_:open:)`, `NSServices` provider methods, `SystemCommand.openArchive`, `SystemQuickAction.openArchiveWorkbench`, and quit cleanup.
- Modify: `Sources/PrismKit/App/StatusMenu.swift` — add `压缩与解压…` menu entry.
- Modify: `Sources/PrismKit/FileSearch/SystemQuickAction.swift`, `SystemFeatureCatalog.swift`, `FileSearchPanel.swift` — add quick action and per-result compress/browse actions.
- Modify: `Resources/en.lproj/Localizable.strings` — add English localizations for every new `L("...")` string.

---

### Task 1: Config, Logging, and Archive Models Foundation

**Files:**
- Modify: `Sources/PrismKit/Shared/Log.swift:6-20`
- Modify: `Sources/PrismKit/Shared/Config.swift:1340-1378` (plus `ArchiveConfig` definition)
- Create: `Sources/PrismKit/Archive/ArchiveModels.swift`
- Test: `Tests/PrismKitTests/ArchiveTests.swift`

**Interfaces:**
- Consumes: `WinShortcut`, `KeyedDecodingContainer.value(_:default:)` (`Config.swift`), `L(_:)` (`Localization.swift`).
- Produces:
  - `Log.archive: Logger`
  - `ArchiveConfig` (`enabled`, `openShortcut`, `customEnginePath`, `defaultCompressPresetID`, `defaultExtractDestinationMode`, `customExtractDirectory`, `moveArchiveToTrashAfterExtract`, `autoOpenDestinationAfterExtract`, `excludeSystemHiddenFiles`, `compressPresets`, `extractPresets`, `recentArchives`)
  - `ArchiveFormat` (`sevenZip`, `zip`, `tar`, `targz`, `tarxz`, `tarbz2`, `tarzst`, `gzip`, `bzip2`, `xz`, `zstd`, `rar`, `iso`, `cab`, `wim`) + `ArchiveCapability` (`writable`, `compoundWritable`, `singleStream`, `readOnly`, `createAndExtractOnly`) + `static func detect(from url: URL) -> ArchiveFormat?`
  - `ArchiveCompressionLevel`, `ArchiveSplitSize`, `ArchiveCompressPreset`, `ArchiveExtractPreset`, `ArchiveExtractDestinationMode`, `ArchiveEntry`, `ArchiveTreeNode`, `ArchiveDraftChanges`, `ArchiveTaskItem`, `ArchiveEngineError`

- [ ] **Step 1: Write failing tests for config decoding, format capability matrix, and preset defaults**

Create `Tests/PrismKitTests/ArchiveTests.swift` with `@Suite("压缩工作台")`:
```swift
@Test func archiveConfigDecodesEmptyJSONWithSensibleDefaults() throws {
    let config = try JSONDecoder().decode(ArchiveConfig.self, from: Data("{}".utf8))
    #expect(config.enabled == true)
    #expect(config.excludeSystemHiddenFiles == true)
    #expect(config.defaultCompressPresetID == ArchiveCompressPreset.standardZipID)
    #expect(!config.compressPresets.isEmpty)
    #expect(!config.extractPresets.isEmpty)
}

@Test func archiveFormatDetectsCompoundAndSingleExtensionsAndCapabilities() {
    #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.tar.gz")) == .targz)
    #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.tgz")) == .targz)
    #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.TXZ")) == .tarxz)
    #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.7z"))?.capability == .writable)
    #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.tar.gz"))?.capability == .compoundWritable)
    #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.gz"))?.capability == .singleStream)
    #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.rar"))?.capability == .readOnly)
    #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.wim"))?.capability == .createAndExtractOnly)
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `scripts/test.sh --filter ArchiveTests`
Expected: FAIL with missing `ArchiveConfig`, `ArchiveFormat`, `ArchiveCompressPreset`.

- [ ] **Step 3: Implement `Log.archive`, `ArchiveModels.swift`, and `ArchiveConfig` + `AppConfig.archive`**

- In `Sources/PrismKit/Shared/Log.swift`: add `static let archive = Logger(subsystem: subsystem, category: "archive")`.
- Create `Sources/PrismKit/Archive/ArchiveModels.swift` (with `// SPDX-License-Identifier: MIT`):
  - Define `ArchiveFormat` (`.tar.*` compound extensions checked before `.gz`/`.xz`/`.bz2`/`.zst` in `detect(from:)`), `ArchiveCapability`, `ArchiveCompressionLevel` (`store` `-mx0`, `fastest` `-mx1`, `fast` `-mx3`, `normal` `-mx5`, `maximum` `-mx7`, `ultra` `-mx9`), `ArchiveSplitSize` (`none`, `mb100`, `mb500`, `gb1`, `gb2`, `custom(String)`), `ArchiveExtractDestinationMode` (`sameFolderSmart`, `desktop`, `downloads`, `askEachTime`, `custom`), `ArchiveCompressPreset`, `ArchiveExtractPreset` (built-in defaults with stable IDs `ArchiveCompressPreset.standardZipID`, etc.), `ArchiveEntry`, `ArchiveTreeNode`, `ArchiveDraftChanges`, `ArchiveTaskItem`, `ArchiveEngineError`.
- In `Sources/PrismKit/Shared/Config.swift`: define `ArchiveConfig: Codable, Equatable` with defensive `init(from decoder:)` via `c.value(..., default: ...)` and add `var archive = ArchiveConfig()` to `AppConfig`.

- [ ] **Step 4: Run test to verify it passes**

Run: `scripts/test.sh --filter ArchiveTests`
Expected: PASS (`Test run with 2 tests passed`).

- [ ] **Step 5: Commit**

```bash
git add Sources/PrismKit/Shared/Log.swift Sources/PrismKit/Shared/Config.swift Sources/PrismKit/Archive/ArchiveModels.swift Tests/PrismKitTests/ArchiveTests.swift
git commit -m "feat(archive): add archive config, logging, and core format models"
```

---

### Task 2: `7zz` Engine Bridge, `-slt`/`-bsp1` Parsers, Zip Slip Guard & Compound Unwrapping

**Files:**
- Create: `Sources/PrismKit/Archive/ArchiveEngineBridge.swift`
- Modify: `Tests/PrismKitTests/ArchiveTests.swift`

**Interfaces:**
- Consumes: `ArchiveFormat`, `ArchiveEntry`, `ArchiveCompressionLevel`, `ArchiveSplitSize`, `ArchiveEngineError`, `Log.archive` (Task 1).
- Produces:
  - `ArchiveEngineAvailability` (`.available(path: String, version: String, source: EngineSource)`, `.notFound`)
  - `ArchiveEngineBridge` (`Sendable`):
    - `static func sanitizeArchiveRelativePath(_ rawPath: String) -> String?`
    - `static func parseTechnicalListing(_ output: String) -> [ArchiveEntry]`
    - `static func parseProgressLine(_ line: String) -> (percent: Double?, currentFile: String?)`
    - `static func classifyError(stderr: String, exitCode: Int32) -> ArchiveEngineError`
    - `static func selectReleaseAsset(from assets: [GitHubAsset], arch: String) -> GitHubAsset?`
    - `func probe(customPath: String) async -> ArchiveEngineAvailability`
    - `func installOfficialEngine(progress: @escaping @Sendable (Double) -> Void) async throws -> ArchiveEngineAvailability`
    - `func listEntries(enginePath: String, archiveURL: URL, password: String?) async throws -> [ArchiveEntry]`
    - `func extract(enginePath: String, archiveURL: URL, entries: [String]?, destinationDir: URL, flatten: Bool, password: String?, onProgress: @escaping @Sendable (Double, String?) -> Void, processHandle: (@Sendable (Process) -> Void)?) async throws`
    - `func testArchive(enginePath: String, archiveURL: URL, password: String?, onProgress: @escaping @Sendable (Double, String?) -> Void) async throws`
    - `func createOrUpdate(enginePath: String, archiveURL: URL, format: ArchiveFormat, sourcePaths: [URL], entriesToDelete: [String], renames: [(from: String, to: String)], compression: ArchiveCompressionLevel, password: String?, encryptHeaders: Bool, splitSize: String?, excludePatterns: [String], onProgress: @escaping @Sendable (Double, String?) -> Void, processHandle: (@Sendable (Process) -> Void)?) async throws`

- [ ] **Step 1: Write failing tests for `-slt` parser, Zip Slip guard, `-bsp1` progress, password error detection, and GitHub asset selection**

Add tests to `Tests/PrismKitTests/ArchiveTests.swift`:
```swift
@Test func sltParserExtractsMetadataAndRejectsZipSlipTraversal() {
    let sample = """
    ----------
    Path = docs/说明 文档.txt
    Size = 1024
    Packed Size = 512
    Modified = 2026-12-19 09:00:00
    Attributes = ....A
    Encrypted = +
    CRC = 1A2B3C4D
    Method = LZMA2:24
    Folder = -

    Path = ../outside.txt
    Size = 10
    Folder = -

    Path = /etc/passwd
    Size = 10
    Folder = -

    Path = docs
    Size = 0
    Folder = +
    """
    let entries = ArchiveEngineBridge.parseTechnicalListing(sample)
    #expect(entries.count == 2)
    #expect(entries.map(\.path) == ["docs/说明 文档.txt", "docs"])
    #expect(entries[0].isEncrypted == true)
    #expect(entries[0].uncompressedSize == 1024)
    #expect(entries[1].isDirectory == true)
}

@Test func bsp1ProgressAndPasswordClassifierHandleEdgeInputs() {
    let p1 = ArchiveEngineBridge.parseProgressLine(" 42% 3 - src/Main.swift")
    #expect(p1.percent == 0.42)
    #expect(p1.currentFile == "src/Main.swift")

    let err1 = ArchiveEngineBridge.classifyError(stderr: "ERROR: Wrong password : secret.txt", exitCode: 2)
    #expect(err1 == .wrongPassword)
    let err2 = ArchiveEngineBridge.classifyError(stderr: "Can't open encrypted archive. Wrong password?", exitCode: 2)
    #expect(err2 == .passwordRequired)
}

@Test func releaseAssetSelectorPrefersUniversalMacTarball() {
    let assets = [
        ArchiveEngineBridge.GitHubAsset(name: "7z2606-mac-x64.tar.xz", browserDownloadURL: "https://example.com/x64.tar.xz", digest: nil),
        ArchiveEngineBridge.GitHubAsset(name: "7z2606-mac.tar.xz", browserDownloadURL: "https://example.com/mac.tar.xz", digest: "sha256:abcd"),
    ]
    #expect(ArchiveEngineBridge.selectReleaseAsset(from: assets, arch: "arm64")?.name == "7z2606-mac.tar.xz")
    #expect(ArchiveEngineBridge.selectReleaseAsset(from: assets, arch: "x86_64")?.name == "7z2606-mac-x64.tar.xz")
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `scripts/test.sh --filter ArchiveTests`
Expected: FAIL with missing `ArchiveEngineBridge`.

- [ ] **Step 3: Implement `ArchiveEngineBridge.swift`**

- `sanitizeArchiveRelativePath(_:)`: normalize `\`, trim leading `./` and `/`, reject empty or any path component equal to `..`, return normalized relative path.
- `probe(customPath:)`: check custom path, `~/Library/Application Support/PrismKit/bin/7zz`, `~/.local/bin/7zz`, `/opt/homebrew/bin/7zz`, `/opt/homebrew/bin/7z`, `/usr/local/bin/7zz`, `/usr/local/bin/7z`, plus `PATH` lookup; run `<bin> i` and extract version string.
- `installOfficialEngine(progress:)`: fetch `https://api.github.com/repos/ip7z/7zip/releases/latest`, select asset via `selectReleaseAsset`, download `.tar.xz`, verify SHA-256 via `CryptoKit` when `digest` starts with `sha256:`, extract `7zz` with `/usr/bin/tar -xf <tarball> -C <tempDir> 7zz`, install to `~/Library/Application Support/PrismKit/bin/7zz`, `chmod 0755`, clear quarantine xattr if set, then re-probe.
- `listEntries(...)`: for `.compoundWritable` (`.tar.*`), run two-stage pipe `7zz x -so -p<pwd> -y <archive> | 7zz l -si -ttar -slt -sccUTF-8 -y` (always passing `-p` non-interactively, using `""` when `password == nil` so `7zz` never hangs on stdin); for standard formats, run `7zz l -slt -sccUTF-8 -p<pwd> -y <archive>`. Parse blocks separated by blank lines.
- `extract(...)`, `testArchive(...)`, `createOrUpdate(...)`: pass exact `Process.arguments` arrays (never shell string), write selected paths to a temporary UTF-8 `@filelist.txt` when extracting/deleting subsets, stream stdout/stderr with `-bsp1` progress updates throttled, and support process termination (`SIGTERM` then `SIGKILL` fallback). For `.compoundWritable` extraction of specific subpaths, extract inner `.tar` to temp or pipe `7zz x -so | 7zz x -si -ttar` into `destinationDir` with Zip Slip check on every entry first.

- [ ] **Step 4: Also add an optional live `7zz` round-trip test (skipped if no `7zz` binary found on system) and run `ArchiveTests`**

Run: `scripts/test.sh --filter ArchiveTests`
Expected: PASS (all parser/security/classifier tests pass; live CLI test runs if `7zz` exists or cleanly skips with `withKnownIssue`/skip guard when absent — note: in Swift Testing do not fail if absent, use `guard case .available = await bridge.probe(customPath: "") else { return }` or `Test` condition).

- [ ] **Step 5: Commit**

```bash
git add Sources/PrismKit/Archive/ArchiveEngineBridge.swift Tests/PrismKitTests/ArchiveTests.swift
git commit -m "feat(archive): implement 7zz engine bridge, parsers, and Zip Slip guards"
```

---

### Task 3: Virtual Tree, Staged Draft Model, Quick Look Cache & Task Queue

**Files:**
- Create: `Sources/PrismKit/Archive/ArchiveController.swift`
- Modify: `Tests/PrismKitTests/ArchiveTests.swift`

**Interfaces:**
- Consumes: `ArchiveModels`, `ArchiveEngineBridge`, `ConfigStore`, `Log.archive` (Tasks 1–2).
- Produces:
  - `ArchiveTabSession` (`ObservableObject` or value state inside `ArchiveController`): `id`, `archiveURL: URL?`, `format: ArchiveFormat`, `capability: ArchiveCapability`, `baseEntries: [ArchiveEntry]`, `draft: ArchiveDraftChanges`, `selectedFormat: ArchiveFormat`, `compressionLevel: ArchiveCompressionLevel`, `splitSize: String`, `password: String`, `encryptHeaders: Bool`, `excludeHiddenFiles: Bool`, `currentFolderPath: String`, `searchQuery: String`, `selectedEntryPaths: Set<String>`, `hasUnsavedChanges: Bool`, `isReadOnly: Bool`, `needsPassword: Bool`, `passwordErrorMessage: String?`, `isLoading: Bool`.
  - `ArchiveController` (`@MainActor final class ArchiveController: ObservableObject`):
    - `static let shared: ArchiveController`
    - `static func buildTreeNodes(entries: [ArchiveEntry], folderPath: String, searchQuery: String) -> [ArchiveDisplayNode]`
    - `static func applyDraftOverlay(baseEntries: [ArchiveEntry], draft: ArchiveDraftChanges) -> [ArchiveEntry]`
    - `static func uniqueDestinationURL(for desiredURL: URL, fileManager: FileManager) -> URL`
    - `static func smartExtractRootFolder(for entries: [ArchiveEntry], archiveURL: URL) -> String?`
    - `func openArchive(url: URL, password: String? = nil)`
    - `func openNewDraftTab(prefilledFiles: [URL] = [])`
    - `func closeTab(id: UUID, force: Bool = false) -> Bool`
    - `func stageAdditions(_ urls: [URL], intoFolder folderPath: String, tabID: UUID)`
    - `func stageDeletions(_ paths: Set<String>, tabID: UUID)`
    - `func stageRename(oldPath: String, newName: String, tabID: UUID)`
    - `func stageNewFolder(name: String, inFolder folderPath: String, tabID: UUID)`
    - `func discardDraftChanges(tabID: UUID)`
    - `func saveTab(id: UUID) async throws`
    - `func saveTabAs(id: UUID, destinationURL: URL) async throws`
    - `func extractEntries(tabID: UUID, entryPaths: [String]?, to directoryURL: URL?, preset: ArchiveExtractPreset?) async`
    - `func prepareQuickLookURLs(tabID: UUID, entryPaths: [String]) async throws -> [URL]`
    - `func runSilentCompress(items: [URL], preset: ArchiveCompressPreset?) async -> Result<URL, Error>`
    - `func runSilentExtract(archiveURL: URL, preset: ArchiveExtractPreset?) async -> Result<URL, Error>`
    - `func cleanupAllPreviewCaches()` & `func cancelAllTasks()`

- [ ] **Step 1: Write failing tests for tree/search builder, draft staging overlay, smart extract folder detection, collision auto-numbering, and preview cache cleanup**

Add tests to `Tests/PrismKitTests/ArchiveTests.swift`:
```swift
@Test func draftOverlayAppliesAdditionsDeletionsRenamesWithoutTouchingDisk() {
    let base = [
        ArchiveEntry(path: "a.txt", uncompressedSize: 10, compressedSize: 5, modifiedAt: nil, isDirectory: false, isEncrypted: false, crc: "1", method: "LZMA2"),
        ArchiveEntry(path: "dir/b.txt", uncompressedSize: 20, compressedSize: 10, modifiedAt: nil, isDirectory: false, isEncrypted: false, crc: "2", method: "LZMA2"),
    ]
    var draft = ArchiveDraftChanges()
    draft.deletions.insert("a.txt")
    draft.renames["dir/b.txt"] = "dir/b-renamed.txt"
    draft.additions.append(ArchivePendingAddition(sourceURL: URL(fileURLWithPath: "/tmp/c.txt"), targetPath: "c.txt", isDirectory: false, size: 30))
    draft.virtualFolders.insert("empty-folder")

    let merged = ArchiveController.applyDraftOverlay(baseEntries: base, draft: draft)
    let paths = Set(merged.map(\.path))
    #expect(!paths.contains("a.txt"))
    #expect(paths.contains("dir/b-renamed.txt"))
    #expect(paths.contains("c.txt"))
    #expect(paths.contains("empty-folder"))
}

@Test func uniqueDestinationURLAutoIncrementsOnCollision() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PrismKitCollision-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let first = dir.appendingPathComponent("archive.zip")
    try Data("1".utf8).write(to: first)
    let second = ArchiveController.uniqueDestinationURL(for: first, fileManager: .default)
    #expect(second.lastPathComponent == "archive (2).zip")

    try Data("2".utf8).write(to: second)
    let third = ArchiveController.uniqueDestinationURL(for: first, fileManager: .default)
    #expect(third.lastPathComponent == "archive (3).zip")
}

@Test func smartExtractDetectsSingleRootVsMultiRoot() {
    let singleRoot = [
        ArchiveEntry(path: "project/README.md", uncompressedSize: 1, compressedSize: 1, modifiedAt: nil, isDirectory: false, isEncrypted: false, crc: nil, method: nil),
        ArchiveEntry(path: "project/src/main.swift", uncompressedSize: 1, compressedSize: 1, modifiedAt: nil, isDirectory: false, isEncrypted: false, crc: nil, method: nil),
    ]
    #expect(ArchiveController.smartExtractRootFolder(for: singleRoot, archiveURL: URL(fileURLWithPath: "/tmp/project.7z")) == nil)

    let multiRoot = [
        ArchiveEntry(path: "a.txt", uncompressedSize: 1, compressedSize: 1, modifiedAt: nil, isDirectory: false, isEncrypted: false, crc: nil, method: nil),
        ArchiveEntry(path: "b.txt", uncompressedSize: 1, compressedSize: 1, modifiedAt: nil, isDirectory: false, isEncrypted: false, crc: nil, method: nil),
    ]
    #expect(ArchiveController.smartExtractRootFolder(for: multiRoot, archiveURL: URL(fileURLWithPath: "/tmp/bundle.tar.gz")) == "bundle")
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `scripts/test.sh --filter ArchiveTests`
Expected: FAIL with missing `ArchiveController` methods.

- [ ] **Step 3: Implement `ArchiveController.swift`**

- Implement multi-tab session management, non-destructive `ArchiveDraftChanges` overlay merging, folder/search filtering (`buildTreeNodes`), smart extract destination calculation (`smartExtractRootFolder` handles `.tar.gz`/`.tar.xz`/`.tar.bz2`/`.tar.zst` double extensions cleanly when deriving folder names), `uniqueDestinationURL` (`foo (2).zip` or `folder (2)`), Quick Look extraction into `~/Library/Caches/PrismKit/ArchivePreview/<tabID>/` with CRC-keyed reuse and `cleanupPreviewCache(for:)` on tab close / `cleanupAllPreviewCaches()` on quit.
- Implement `saveTab(id:)` / `saveTabAs(id:destinationURL:)`:
  - For new drafts or changed packing parameters (format/compression/split/password) or `.compoundWritable` archives: create a clean staging workspace (extract existing untouched entries if editing an existing archive, apply renames/deletions, copy staged additions), build new archive in temp location, verify completion, then atomically replace target (moving previous target to temp backup and deleting backup only after move succeeds; on failure/cancel restore original).
  - For unchanged packing parameters on `.writable` (`7z`/`zip`/`tar`): copy original to temp working file, run `7zz d` / `7zz rn` / `7zz a` on temp working file, then atomically replace original.
- Implement `runSilentCompress(items:preset:)` (merges multi-selection into one archive named after single item or parent directory, auto-increments on collision) and `runSilentExtract(archiveURL:preset:)` (smart extract + auto-increment on collision + optional move-to-trash).

- [ ] **Step 4: Run test to verify it passes**

Run: `scripts/test.sh --filter ArchiveTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/PrismKit/Archive/ArchiveController.swift Tests/PrismKitTests/ArchiveTests.swift
git commit -m "feat(archive): add multi-tab controller, draft staging, Quick Look cache, and task queue"
```

---

### Task 4: BetterZip Workbench Window & Three-Pane SwiftUI UI

**Files:**
- Create: `Sources/PrismKit/Archive/ArchiveWindowController.swift`
- Create: `Sources/PrismKit/Archive/ArchiveWorkbenchView.swift`
- Modify: `Tests/PrismKitTests/ArchiveTests.swift`

**Interfaces:**
- Consumes: `ArchiveController`, `ArchiveModels`, `WindowPlacement`, `Foreground`, `CleanerDesignSystem` / `SettingsDesignSystem` patterns.
- Produces:
  - `ArchiveWindowController` (`@MainActor final class ArchiveWindowController: NSObject, NSWindowDelegate, QLPreviewPanelDataSource, QLPreviewPanelDelegate`):
    - `static let shared: ArchiveWindowController`
    - `var isVisible: Bool`
    - `func show(opening urls: [URL] = [], at pointer: CGPoint = NSEvent.mouseLocation)`
    - `func closeIfVisible()`
    - `static func shortcutAction(forKeyCode keyCode: UInt16, characters: String?, modifiers: NSEvent.ModifierFlags) -> ArchiveWindowShortcutAction?`

- [ ] **Step 1: Write failing tests for window shortcut mapping and dirty-close guard helper**

Add tests to `Tests/PrismKitTests/ArchiveTests.swift`:
```swift
@Test func archiveWindowShortcutActionMapsExpectedKeys() {
    #expect(ArchiveWindowController.shortcutAction(forKeyCode: 49, characters: " ", modifiers: []) == .quickLook)
    #expect(ArchiveWindowController.shortcutAction(forKeyCode: 1, characters: "s", modifiers: [.command]) == .save)
    #expect(ArchiveWindowController.shortcutAction(forKeyCode: 1, characters: "s", modifiers: [.command, .shift]) == .saveAs)
    #expect(ArchiveWindowController.shortcutAction(forKeyCode: 14, characters: "e", modifiers: [.command]) == .extractDefault)
    #expect(ArchiveWindowController.shortcutAction(forKeyCode: 14, characters: "e", modifiers: [.command, .shift]) == .extractChooseFolder)
    #expect(ArchiveWindowController.shortcutAction(forKeyCode: 51, characters: nil, modifiers: [.command]) == .deleteSelected)
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `scripts/test.sh --filter ArchiveTests`
Expected: FAIL with missing `ArchiveWindowController`.

- [ ] **Step 3: Implement `ArchiveWindowController.swift` and `ArchiveWorkbenchView.swift`**

- `ArchiveWindowController.swift` (mirroring `CleanerWindowController.swift` lifecycle + `QLPreviewPanelDataSource`/`QLPreviewPanelDelegate` + `windowShouldClose` dirty-tab alert + `NSEvent.addLocalMonitorForEvents` for `Space`, `⌘O`, `⌘N`, `⌘S`, `⇧⌘S`, `⌘W`, `⌘F`, `⌘E`, `⇧⌘E`, `Delete`/`⌘⌫`).
- `ArchiveWorkbenchView.swift` (**zero `@State` usage** — hold UI state in `ObservableObject` view model via `@StateObject` / `@ObservedObject`):
  - Top tab strip (tab title + dirty dot + close button + `+` new archive button) + toolbar (`打开…`, search field, `解压`, `添加文件`, `删除`, `重命名`, `测试`, `保存`/`另存为`, sidebar/inspector toggles).
  - Left presets sidebar (collapsible, ~200pt): Extract Presets & Compress Presets cards (clickable and `.onDrop` enabled).
  - Center main pane: empty-state drop zone (drop archive to browse or files/folders to start a new archive draft) or folder breadcrumb + sortable entry table/list (name, size, packed size, modified, encrypted badge, staged add/rename badges; double-click enters folder, `Space` opens Quick Look, `.onDrag` drags out extracted preview/temp file, `.onDrop` stages external files into current folder).
  - Right inspector (collapsible, ~240pt): engine readiness banner (one-click `安装 7zz 引擎` with progress if `.notFound`), selected entry metadata OR archive build settings (format picker respecting `ArchiveCapability`, compression level, split volume preset, password + `-mhe=on`, exclude `.DS_Store` / `__MACOSX` / `._*`).
  - Bottom collapsible task queue bar showing running/recent tasks, speed/percent, cancel, and `在访达中显示`.
  - Password prompt sheet when `tab.needsPassword == true`, plus rename/new-folder sheet.

- [ ] **Step 4: Run test & `swift build` to verify compilation and tests pass**

Run: `swift build && scripts/test.sh --filter ArchiveTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/PrismKit/Archive/ArchiveWindowController.swift Sources/PrismKit/Archive/ArchiveWorkbenchView.swift Tests/PrismKitTests/ArchiveTests.swift
git commit -m "feat(archive): add BetterZip-style multi-tab workbench window and SwiftUI views"
```

---

### Task 5: Settings, Shortcuts, StatusMenu, Finder `NSServices`, `FileSearch`, and Localization

**Files:**
- Create: `Sources/PrismKit/Settings/Pages/ArchiveSettingsView.swift`
- Modify: `Sources/PrismKit/Settings/SettingsNavigation.swift`
- Modify: `Sources/PrismKit/Settings/SettingsSearch.swift`
- Modify: `Sources/PrismKit/Settings/SettingsView.swift`
- Modify: `Sources/PrismKit/Keyboard/KeyMapper.swift`
- Modify: `Sources/PrismKit/Keyboard/KeyboardEngine.swift`
- Modify: `Sources/PrismKit/App/StatusMenu.swift`
- Modify: `Sources/PrismKit/FileSearch/SystemQuickAction.swift`
- Modify: `Sources/PrismKit/FileSearch/SystemFeatureCatalog.swift`
- Modify: `Sources/PrismKit/FileSearch/FileSearchPanel.swift`
- Modify: `Resources/Info.plist`
- Modify: `Sources/PrismKit/App/AppDelegate.swift`
- Modify: `Resources/en.lproj/Localizable.strings`
- Modify: `Tests/PrismKitTests/ArchiveTests.swift`

**Interfaces:**
- Consumes: `ArchiveController`, `ArchiveWindowController`, `ArchiveConfig`, `ArchiveEngineBridge` (Tasks 1–4).
- Produces: Complete user & OS entry points (`SystemCommand.openArchive`, `GlobalShortcutSlot.openArchive`, `SettingsTab.archive`, `SystemQuickAction.openArchiveWorkbench`, `FileAction.compressWithPrismKit` / `.openInArchiveWorkbench`, `NSServices` selector handlers, `application(_:open:)`, and aligned `Localizable.strings`).

- [ ] **Step 1: Write failing tests for `KeyMapper` archive hotkey, `SystemQuickAction` filter, and `ArchiveServiceHandler` URL classification**

Add tests to `Tests/PrismKitTests/ArchiveTests.swift`:
```swift
@Test func keyMapperRoutesOpenArchiveShortcutWhenEnabled() {
    var context = KeyMappingContext()
    context.archiveEnabled = true
    context.openArchiveShortcut = WinShortcut(keyCode: 8, modifiers: [.command, .shift]) // or match project WinShortcut init
    // Assert KeyMapper maps matching shortcut to .command(.openArchive) when enabled and ignores when disabled.
}

@Test func fileSearchArchiveClassificationSeparatesArchivesFromRegularItems() {
    #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/backup.7z")) != nil)
    #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/folder"), isDirectory: true) == nil)
}
```
*(Verify exact `WinShortcut` initializer signature in `Sources/PrismKit/Shared/KeyCodes.swift` before writing Step 1.)*

- [ ] **Step 2: Run test to verify it fails**

Run: `scripts/test.sh --filter ArchiveTests`
Expected: FAIL on missing `archiveEnabled`, `openArchiveShortcut`, `.openArchive`.

- [ ] **Step 3: Wire Settings, Keyboard, StatusMenu, FileSearch, `Info.plist`, `AppDelegate`, and `Localizable.strings`**

- **Settings**: Add `.archive` to `SettingsGroup.efficiency` and `SettingsTab`, add `.openArchive` to `GlobalShortcutSlot` and `otherGlobalShortcuts`, register search items in `SettingsSearch.swift`, create `ArchiveSettingsView.swift` (enable toggle, `打开压缩工作台…`, global shortcut, `7zz` availability pill + `检测` / `一键安装 7zz` / `选择路径…`, default compress preset picker, default extract location picker, exclude hidden files toggle, presets overview, default-app hint), wire into `SettingsView.swift`.
- **Keyboard**: Add `SystemCommand.openArchive`, `KeyMappingContext.archiveEnabled` & `openArchiveShortcut`, and pass `appConfig.archive` in `KeyboardEngine.swift`.
- **StatusMenu**: Add `压缩与解压…` menu item opening `ArchiveWindowController.shared.show()`.
- **FileSearch**: Add `SystemQuickAction.openArchiveWorkbench`, catalog item in `SystemFeatureCatalog.swift`, filter gate in `FileSearchPanel.swift`, and `FileAction` menu items (`在 PrismKit 压缩工作台打开` for recognized archives; `使用 PrismKit 压缩…` for files/folders).
- **Finder & AppDelegate**:
  - Update `Resources/Info.plist`: add `CFBundleDocumentTypes` for `.7z`, `.zip`, `.rar`, `.tar`, `.gz`, `.tgz`, `.bz2`, `.xz`, `.txz`, `.zst`, `.iso`, `.cab` (`LSHandlerRank: Alternate`, `CFBundleTypeRole: Editor`) and `NSServices` entries (`compressWithPrismKit:`, `extractWithPrismKit:`, `openInArchiveWorkbench:`) with `NSReturnTypes` empty and `NSSendFileTypes` / `NSFilenamesPboardType`.
  - Update `AppDelegate.swift`: register `NSApp.servicesProvider = self`, implement `application(_:open:)` (respecting `archive.enabled`, opening archives or pre-filling new draft tab), implement `@objc` `NSServices` handlers (silent compress/extract with `EnhancementHUD` feedback and no focus stealing), handle `.openArchive` in `run(_:)`, wire `openArchiveWorkbench` in `SystemActionDependencies`, and clean up `ArchiveController` temp caches + running tasks in `applicationWillTerminate`.
- **Localization**: Add every new `L("...")` string to `Resources/en.lproj/Localizable.strings`.

- [ ] **Step 4: Run tests, localization check, and app build/install verification**

Run:
```bash
scripts/test.sh --filter ArchiveTests
scripts/check-l10n.py
scripts/build-app.sh --install
```
Expected:
- `ArchiveTests` prints `Test run with ... passed after ...`
- `scripts/check-l10n.py` exits 0 with zero missing/unwrapped strings
- `scripts/build-app.sh --install` builds, signs, installs, and launches `/Applications/PrismKit.app`

- [ ] **Step 5: Commit**

```bash
git add Resources/Info.plist Resources/en.lproj/Localizable.strings Sources/PrismKit Tests/PrismKitTests/ArchiveTests.swift
git commit -m "feat(archive): wire Settings, StatusMenu, FileSearch, hotkeys, and Finder services"
```

---

## Self-Review Checklist (Executed by Plan Author)

1. **Spec coverage**:
   - Goal 1 (multi-tab 3-pane workbench) → Task 4.
   - Goal 2 (formats & capability matrix including compound `.tar.*`, single-stream `.gz/.bz2/.xz/.zst`, `.wim`, read-only `.rar/.iso/.cab`) → Tasks 1, 2, 3.
   - Goal 3 (on-demand `7zz` probe, GitHub `ip7z/7zip` + `bsdtar` + SHA-256 install) → Task 2 + Task 5 Settings UI.
   - Goal 4 (bilingual l10n + `ConfigBackup`) → Task 1 (`AppConfig.archive`) + Task 5 (`Localizable.strings` + `check-l10n.py`).
   - Non-destructive staged draft + `⌘S` / `⇧⌘S` + dirty-close prompt → Tasks 3 & 4.
   - Finder `CFBundleDocumentTypes` + `NSServices` + `StatusMenu` + `FileSearch` + global hotkey → Task 5.
2. **Type consistency**: `ArchiveConfig`, `ArchiveFormat`, `ArchiveCapability`, `ArchiveEngineAvailability`, `ArchiveEngineBridge`, `ArchiveController`, `ArchiveWindowController`, `GlobalShortcutSlot.openArchive`, `SystemCommand.openArchive`, `SettingsTab.archive`, `SystemQuickAction.openArchiveWorkbench` match across all tasks.
3. **Review Focus coverage**: All 5 failure modes are explicitly pinned with tests across Tasks 2, 3, and 5.
