---
version: 1
slug: "ismkit-archive-archiveworkbenchview-swift-8c08295b"
primary_target: "Sources/PrismKit/Archive/ArchiveWorkbenchView.swift"
related_targets: []
---

# Surface Brief: PrismKit Archive Workbench

- **Target**: `Sources/PrismKit/Archive/ArchiveWorkbenchView.swift`, `Sources/PrismKit/Archive/ArchiveWindowController.swift`
- **Mode**: `operate`
- **Approved Sketch**: `.impeccable/mocks/decision/assigned.html`

## Direction contract

- **THESIS**: A BetterZip-grade archive workbench that refuses ten-button toolbars and permanent three-column chrome; the active archive's files own one calm elevated card while tabs, presets, and live progress live in a cohesive macOS `.sidebar` rail.
- **OWN-WORLD**: PrismKit unified desktop design language (`SettingsPalette` light `#F4F4F7` / dark window canvas, translucent `.sidebar` rail with squircle color badges, top-lit elevated white/dark cards with hairline borders, `SettingsGlassPillModifier` Liquid Glass pills, `#007AFF` primary accent, `#5856D6` archive indigo, `#34C759` success green, `#FF9F0A` staged-dirty amber).
- **STORY**: Open or drop an archive/files, scan entries immediately in a crisp tabular card with inline hover `预览`/`解压` pills, drag onto sidebar presets or press `⌘E` / `⌘S`, and watch real-time progress in the bottom sidebar task pod without visual noise.
- **FIRST VIEWPORT**: Left `240pt` `.sidebar` rail (traffic light clearance, `已打开的归档` tabs with squircle badges + dirty dot + `+` button, `一键解压预设` & `打包预设` drop targets, bottom `task-pod` progress card); right canvas (`palette.canvasBackground`) with calm top bar (segmented glass-pill switcher `包内文件` / `草稿改动` / `打包参数`, pill search field, secondary `添加文件` / `保存改动 ⌘S`, primary `智能解压 ⌘E` CTA) above one full-height elevated white/dark card (breadcrumb bar + capability chip + sortable 5-column file list with hover pills, or `CleanerHeroStage`-matched drop hero when empty).
- **FORM**: Structure #5 (`assigned` — Focused File Canvas + Glass Pill Header + Sidebar Task Pod), index 5 of 7 (position 1 of dealt hand `5, 2, 6`), `seed:72c78ae081a4a0bd`.
- **FINISH**: unreviewed and undocumented is unfinished; this build ends with the finish review, the verdict, DESIGN.md, and every shipping raster carrying its provenance.
