---
name: PrismKit
description: Native macOS 14+ productivity and system utility suite with translucent sidebars, top-lit elevated cards, squircle icon badges, and macOS 26+ Liquid Glass adaptation.
colors:
  primary: "#007AFF"
  archive-indigo: "#5856D6"
  cleaner-mint: "#00C7BE"
  success-green: "#34C759"
  warning-amber: "#FF9F0A"
  danger-red: "#FF3B30"
  canvas-light: "#F4F4F7"
  card-light: "#FFFFFF"
  sidebar-light: "#ECEDF2"
  canvas-dark: "#1E1E22"
  card-dark: "#2A2A2F"
  ink-primary: "#1C1C1E"
  ink-secondary: "#6E6E73"
typography:
  headline:
    fontFamily: "-apple-system, BlinkMacSystemFont, PingFang SC, SF Pro Display, sans-serif"
    fontSize: "20px"
    fontWeight: 600
    lineHeight: 1.25
    letterSpacing: "-0.015em"
  title:
    fontFamily: "-apple-system, BlinkMacSystemFont, PingFang SC, SF Pro Text, sans-serif"
    fontSize: "15px"
    fontWeight: 600
    lineHeight: 1.3
    letterSpacing: "-0.01em"
  body:
    fontFamily: "-apple-system, BlinkMacSystemFont, PingFang SC, SF Pro Text, sans-serif"
    fontSize: "13px"
    fontWeight: 400
    lineHeight: 1.45
    letterSpacing: "0em"
  label:
    fontFamily: "-apple-system, BlinkMacSystemFont, PingFang SC, SF Pro Text, sans-serif"
    fontSize: "11.5px"
    fontWeight: 600
    lineHeight: 1.3
    letterSpacing: "0em"
rounded:
  badge: "6px"
  control: "10px"
  card: "12px"
  stage: "16px"
  pill: "999px"
spacing:
  xs: "6px"
  sm: "10px"
  md: "16px"
  lg: "24px"
components:
  button-primary:
    backgroundColor: "{colors.primary}"
    textColor: "{colors.card-light}"
    rounded: "{rounded.control}"
    padding: "8px 14px"
  button-secondary:
    backgroundColor: "{colors.card-light}"
    textColor: "{colors.ink-primary}"
    rounded: "{rounded.control}"
    padding: "8px 14px"
  card-surface:
    backgroundColor: "{colors.card-light}"
    rounded: "{rounded.stage}"
    padding: "16px"
---

# Design System: PrismKit

## Overview

**Creative North Star: "Lucent Native Workbench"**

PrismKit is a calm, native macOS productivity suite that feels built by Apple's own desktop utilities team rather than ported from the web. Windows pair a translucent `.sidebar` navigation rail (`NSVisualEffectView`) with a lightly tinted neutral canvas (`#F4F4F7` in Light mode, system window charcoal in Dark mode) carrying crisp elevated cards with top-lit specular borders.

Information density stays disciplined: primary workspace surfaces foreground the user's real files, metrics, or settings in a single dominant container while secondary presets, live progress pods, and configuration drawers tuck neatly into the sidebar or slide out on demand. Every module speaks one shared visual dialect across Settings, System Cleaner, Performance Monitor, and the Archive Workbench.

**Key Characteristics:**
- Translucent `.sidebar` left rail with squircle color icon badges (`IconBadge`) and soft glass active pills (`SettingsGlassPillModifier`).
- Top-lit elevated card containers (`SettingsCard` / `SettingsPalette`) using vertical hairline border gradients instead of heavy drop shadows.
- Restrained semantic color roles: one primary action accent (`#007AFF`), per-module squircle identity hues, and state-only semantic pills (`#34C759`, `#FF9F0A`, `#FF3B30`).
- Zero `@State` macro dependency, full Light/Dark parity, and automatic macOS 26+ Liquid Glass upgrade via `GlassEffectContainer`.

## Colors

PrismKit follows a Restrained color strategy: cool neutral architectural surfaces let squircle module icons, active selection pills, and semantic status badges provide instant orientation without visual noise.

### Primary
- **System Blue** (`#007AFF`): Primary action CTAs (`智能解压`, `保存`, `一键安装`), active sidebar pill fill, and progress bar indicator.
- **Archive Indigo** (`#5856D6`): Archive Workbench squircle icon identity, encrypted-archive capability pills, and format badges.

### Secondary
- **Cleaner Mint** (`#00C7BE`): System Cleaner module identity and cleanup primary CTA.
- **Success Green** (`#34C759`): Engine readiness pills, staged addition badges (`新增`), and verified checksums.
- **Warning Amber** (`#FF9F0A`): Unsaved draft indicator dots, read-only format badges, and rename pills (`已改名`).
- **Danger Red** (`#FF3B30`): Destructive delete actions and failed task alerts.

### Neutral
- **Light Canvas** (`#F4F4F7`, `SettingsPalette.canvasBackground`): Outer workspace backdrop providing subtle contrast behind pure white cards.
- **Light Elevated Card** (`#FFFFFF` at 94–96% opacity, `SettingsPalette.cardFill`): Primary card and file-table container fill.
- **Translucent Sidebar** (`#ECEDF2` / `NSVisualEffectView.Material.sidebar`): Left navigation rail backdrop with `0.5pt` `sidebarSeparator`.
- **Dark Canvas** (`#1E1E22`, `NSColor.windowBackgroundColor`): Deep charcoal canvas in Dark mode; elevated cards lift via translucent `white.opacity(0.055)` and `white.opacity(0.14)` top border highlight.
- **Primary Ink** (`#1C1C1E` / `.primary`) and **Secondary Ink** (`#6E6E73` / `.secondary`): High-contrast labels, metadata, and tabular numerals.

### Named Rules
**The Single-CTA Rule.** Each toolbar or footer displays at most one solid `System Blue` or `Cleaner Mint` primary button; all sibling actions stay neutral bordered or borderless pills so the user's eye lands immediately on the primary step.

**The Semantic-Only Hue Rule.** Saturated colors appear only on squircle module badges (`IconBadge`), active navigation pills, and live status chips—never as full-bleed decorative gradients behind tables or forms.

## Typography

**Display & UI Font:** System sans stack (`SF Pro Display` / `SF Pro Text` + `PingFang SC` for Simplified Chinese).
**Numeric / Data Voice:** `.monospacedDigit()` on all file sizes, compression ratios, timestamps, and percentages.

**Character:** Tight, legible macOS utility hierarchy with clear weight separation (`semibold` headers over `regular` rows) and tabular alignment across file tables so columns scan cleanly without jitter.

### Hierarchy
- **Headline** (600, `20px`, `1.25` line height, `-0.015em` tracking): Onboarding hero titles (`CleanerHeroStage`) and window-level summaries.
- **Title** (600, `15px`, `1.3` line height, `-0.01em` tracking): Card group headers, sheet titles, and inspector headings.
- **Body** (400–500, `13px`, `1.45` line height): File rows, sidebar items, settings rows, and action buttons.
- **Label** (600, `11.5px`, `1.3` line height): Sidebar section labels, table column headers, and capsule status badges.

### Named Rules
**The Tabular Numerals Rule.** Every file size, packed ratio, timestamp, and progress percentage uses `.monospacedDigit()` so changing values and multi-row columns stay vertically locked.

## Layout

Workbenches follow a clean **two-zone split**: a `216–248pt` translucent `.sidebar` left rail (`fullSizeContentView` with `titlebarAppearsTransparent = true` so content extends smoothly under macOS traffic lights) paired with a `canvasBackground` right workspace.

- **Settings pages**: Centered scrollable column (`maxWidth: 640pt`, `24pt` horizontal padding, `18pt` card spacing).
- **Tool workbenches (Cleaner / Archive)**: Full-bleed responsive canvas (`16–24pt` outer padding) holding one dominant elevated container (`RoundedRectangle(cornerRadius: 16, style: .continuous)`), keeping toolbars to a single uncluttered `48pt` row (`segmented glass pill` + `search pill` + `primary CTA` + overflow `⋯`). On-demand drawers (like packaging options) slide in cleanly only when toggled.

## Elevation & Depth

Depth uses **tonal layering + top-lit hairline borders** rather than heavy drop shadows:
- Base layer: `VisualEffect(.sidebar)` on left rail; `palette.canvasBackground` on main workspace.
- Elevated card layer: `palette.cardFill` stroked with a vertical `0.75pt` linear gradient (`palette.cardBorderTop` → `palette.cardBorderBottom`) plus a soft light-mode ambient shadow (`Color.black.opacity(0.035)`, `radius: 4–5`, `y: 1`; `.clear` in Dark mode where top border highlight carries depth).
- Floating glass layer: `CleanerFloatingToast` / `SettingsGlassPillModifier` using native `glassEffect` on macOS 26+ and `.ultraThinMaterial` + specular border fallback on macOS 14–15.

### Named Rules
**The Top-Lit Hairline Rule.** Every elevated card and glass pill uses a vertical top-to-bottom stroke gradient (`white` highlight on top, soft fade below) instead of flat uniform 1px gray strokes.

## Shapes

- **Continuous Squircle Corners (`style: .continuous`)** everywhere: `6px` for `24pt` sidebar squircle icon badges, `10px` for buttons/inputs/sidebar rows, `12px` for `SettingsCard` & sidebar task pods, `14–16px` for primary hero & workbench file canvas cards, and `999px` capsules for search pills, status tags, and floating toasts.

## Components

### Buttons
- **Unified Scale (`PrismButtonSize`):**
  - **Hero (`.hero` / `.large`, 36pt min height, 8pt continuous rounded rectangle):** Empty-state heroes and completion stages only; always set `.buttonBorderShape(.roundedRectangle(radius: 8))` so normal and hover states stay aligned across SDK 14 and macOS 26+.
  - **Standard (`.standard` / `.regular`, 28pt min height, default):** All interactive buttons, menus, and pickers in `>= 880pt` primary workbenches (including AI Workbench and Download Center), `48pt` toolbars, `PrismActionBar` footers, sheets/dialogs, `SettingsRow` actions, `SettingsBanner` primary actions, and `ArchiveSoftwareStageCard` bars.
  - **Compact (`.compact` / `.small` + `minHeight: 24pt`):** Reserved strictly for `<= 368pt` menu bar popovers and ultra-narrow floating panels/toasts (`Performance`, `StatusTrio`, `Battery`, `Clipboard`, `SyncFileToast`, etc.).
  - **Hard Ban:** Interactive `Button`, `Menu`, and `Picker` controls NEVER use `.controlSize(.mini)` (reserved strictly for `ProgressView` spinners).
- **Icon Buttons (`PrismIconButtonSize`):** Always framed with explicit hitboxes and soft hover backdrops: **Toolbar** `30×30pt` (`28×28pt` circle allowed on glass popover headers), **Row** `28×28pt` (default), **Compact** `24×24pt` (strict floor; only search-field clear `22×22pt` and swatch/dot pickers `20–24pt` are exempt).
- **Modifier Order:** Always place `.nativeButtonHover()` before `.controlSize(...)`.

### Chips / Pills
- **Static Badges (`PrismBadgePill`, 18–20pt):** Borderless translucent capsule for read-only metadata and status.
- **Interactive Chips (`PrismChipButton`):** Always carries a `0.75pt` hairline border, `HoverReader` fill lift, and minimum height **`26pt` (`.regular`)** or **`24pt` (`.compact`)** so clickable pills are unmistakably distinct from static badges.
- **Segmented Glass Pill:** `SettingsGlassPillModifier` inside a `palette.segmentedTrackFill` track (`12px` outer / `9px` inner pill radius).

### Cards / Containers
- **Corner Style:** `12px` (`SettingsCard`) to `16px` (main workbench canvas card).
- **Background:** `palette.cardFill` on `palette.canvasBackground`.
- **Border:** Top-lit hairline gradient (`0.75pt`).
- **Internal Padding:** `14–20px` horizontal, `12–16px` vertical.

### Inputs / Fields
- **Style:** `palette.searchFieldFill` with `palette.searchFieldBorder` (`10px` rounded or `999px` capsule for search bars), clear icon on non-empty text, explicit shortcut hint (`⌘F`).

- **Layout stability (`NSHostingController`):** Set `host.sizingOptions = []` on fixed/autosaved NSWindows so switching between hero empty states, file tables, and settings tabs never resizes the window frame.
- **Floating Glass (`CleanerFloatingToast`):** Supports semantic `symbol`, `tint`, and `lineLimit` (`info.circle.fill`/`.mint`/1 by default; `.red` + `exclamationmark.triangle.fill` + `lineLimit: 2` for errors).

### Navigation
- **Sidebar Rail:** `216–248pt` `VisualEffect(material: .sidebar)` with `IconBadge` squircles (`22–24pt`), `9–10px` rounded active pill (`#007AFF` fill with white text when `controlActiveState != .inactive`, dimming to `primary.opacity(0.12)` when inactive to preserve button CTA hierarchy), and optional pinned bottom status pod (`Macintosh HD` / `Archive Task Pod`).

## Do's and Don'ts

### Do:
- **Do** reuse `SettingsPalette`, `VisualEffect(.sidebar)`, `SettingsCard`, `SettingsGlassPillModifier`, and `IconBadge` across every PrismKit window.
- **Do** place at most one primary solid CTA per toolbar/footer and tuck infrequent actions into an overflow menu or row-hover pills.
- **Do** use `.monospacedDigit()` on all sizes, ratios, dates, and percentages, and keep Light/Dark mode contrast high (`>= 4.5:1`).
- **Do** avoid `@State` in SwiftUI views (`@StateObject` / `@ObservedObject` / `Binding` only, preserving Xcode Command Line Tools compatibility).

### Don't:
- **Don't** fall back to bare `Color(NSColor.windowBackgroundColor)`, `.bar`, or unstyled `List(selection:)` system gray rows on primary workbenches.
- **Don't** cram 8+ bordered buttons into a single toolbar row or permanently pin 3 heavy columns when browsing files.
- **Don't** nest elevated cards inside elevated cards (use `SettingsCardDivider` hairlines or `palette.nestedCardFill` instead).
- **Don't** use gradient text, zero-offset colored neon glows, or emoji in place of SF Symbol `IconBadge`s.
