# Product

<!-- impeccable:product-schema 1 -->

## Platform

adaptive

## Users

macOS desktop users (developers, creators, and everyday knowledge workers) looking for a fast, keyboard-first productivity and system utility suite that lives quietly in the menu bar without cluttering the Dock.

## Product Purpose

PrismKit unifies high-frequency macOS productivity tools—screenshots/annotations, screen recording & GIF, clipboard history & LAN sync, double-Ctrl file/action search, multi-engine translation, display scaling & DDC control, performance/battery monitoring, system cleanup, and a BetterZip-style 7-Zip archive workbench—into one fast, offline-first, bilingual (Simplified Chinese & English) native menu-bar app.

## Positioning

Instead of installing a dozen fragmented single-purpose utilities with conflicting hotkeys and subscriptions, PrismKit runs as one open-source (MIT) native macOS 14+ menu-bar suite with local-first privacy, unified hotkey conflict detection, and on-demand external CLI bridges (`tw93/Mole`, official `7zz`) that keep the repository license clean and the app lightweight.

## Operating Context

- **Target OS & Runtime**: macOS 14.0+ (universal Apple Silicon + Intel), SwiftUI + AppKit (`LSUIElement = true` menu-bar app, no Dock icon).
- **Build & Distribution**: SwiftPM (`Package.swift`, Swift 5 mode, Xcode Command Line Tools compatible without `@State` macros), signed locally via `scripts/build-app.sh --install`.
- **Usage Rhythm**: Quick global shortcuts (`⌥V`, double-tap `Ctrl`, custom hotkeys), Finder right-click Services (`NSServices`), and focused multi-pane tool workbenches (`System Cleaner`, `Archive Workbench`, `Settings`) positioned automatically on the screen under the pointer.
- **Appearance & Language**: Automatic Light/Dark adaptation (plus macOS 26+ Liquid Glass support), Simplified Chinese and English (`L("...")` + `Localizable.strings`).

## Capabilities and Constraints

- **Product Scope of Current Redesign**: Redesign the newly added BetterZip-style Archive Workbench (`Sources/PrismKit/Archive/`) to match and elevate PrismKit's flagship visual standard (`SettingsView` + `CleanerWindowView`), and formalize PrismKit's shared visual tokens/components in `DESIGN.md` so future surfaces stay cohesive.
- **Operational Posture**: High-efficiency desktop productivity tool—clear hierarchy, scanability, fast keyboard/drag-and-drop workflows, full functionality without visual clutter or button crowding.
- **Archive Safety & Behavior Constraints**: Non-destructive staged draft edits (`⌘S` / `⇧⌘S` to write), strict Zip Slip path validation, compound `.tar.*` transparent unwrapping, and external `7zz` invocation without bundling non-MIT source.

## Brand Commitments

- Keep the `PrismKit` name, existing app icon (`Resources/AppIcon.icns`), and menu-bar-resident (`LSUIElement = true`) architecture.
- Keep `SettingsPalette`, translucent `.sidebar` navigation, elevated rounded cards, and `CleanerHeroStage` / squircle icon family recognizable across PrismKit workbenches.

## Evidence on Hand

- Established visual design system code: `Sources/PrismKit/Settings/SettingsDesignSystem.swift`, `Sources/PrismKit/Cleaner/CleanerDesignSystem.swift`, `Sources/PrismKit/Cleaner/CleanerWindowView.swift`, `Sources/PrismKit/Settings/SettingsView.swift`.
- Reference Light/Dark captures: `docs/images/settings-light.png`, `docs/images/settings-dark.png`, `docs/images/cleaner-light.png`, `docs/images/cleaner-dark.png`.

## Product Principles

- **Calm Efficiency**: Surfaces stay quiet and scannable at rest; primary actions stand out cleanly while secondary controls stay organized without crowding.
- **Direct Manipulation**: Drag-and-drop, keyboard shortcuts, and inline state feedback replace multi-step modal dialogs wherever safe.
- **Non-Destructive Confidence**: Irreversible or disk-mutating actions stage changes clearly and preview outcomes before committing.
- **Native Craft**: Windows feel unmistakably built for macOS 14+ and macOS 26+ Liquid Glass, adapting seamlessly between Light and Dark modes.
