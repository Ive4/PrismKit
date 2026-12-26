---
name: PrismKit
description: Native macOS 14+ productivity and system utility suite using the Purge-inspired Warm Graphite design system with flat hairline cards, monochrome navigation, pill buttons, and full Light/Dark parity.
colors:
  surface-base-light: "#F6F5F3"
  surface-base-dark: "#171615"
  surface-card-light: "#FFFFFF"
  surface-card-dark: "#1E1D1C"
  fill-secondary-light: "#EFEDEA"
  fill-secondary-dark: "#282725"
  border-subtle-light: "#E6E3DF"
  border-subtle-dark: "#302F2D"
  border-strong-light: "#D5D2CD"
  border-strong-dark: "#3D3B38"
  text-primary-light: "#2E2D2B"
  text-primary-dark: "#ECEAE6"
  text-secondary-light: "#64625E"
  text-secondary-dark: "#A6A39D"
  action-primary-light: "#353431"
  action-primary-dark: "#ECEAE6"
  action-destructive-light: "#D1312A"
  action-destructive-dark: "#D9372D"
typography:
  page-title: "20pt semibold"
  section-title: "15pt semibold"
  body: "13pt regular"
  callout: "12pt regular"
  metadata: "11pt regular"
  numbers: "SF Rounded .monospacedDigit()"
rounded:
  xs: "4px"
  sm: "6px"
  md: "8px"
  lg: "14px"
  xl: "18px"
  pill: "999px"
---

# Design System: PrismKit (Warm Graphite)

PrismKit follows a **Purge-inspired Warm Graphite** design language defined in [`Sources/PrismKit/Shared/PrismDesignSystem.swift`](Sources/PrismKit/Shared/PrismDesignSystem.swift). Warm neutral surfaces, flat hairline cards without drop shadows, monochrome navigation, and pill action buttons keep visual noise low across Settings, Download, Archive, Cleaner, Popovers, and floating panels.

## Color System (`PrismColors`)

All tokens automatically resolve for Light (`aqua`) and Dark (`darkAqua`) appearances.

| Token | Light | Dark | Purpose |
| --- | --- | --- | --- |
| `textPrimary` | `#2E2D2B` | `#ECEAE6` | Primary text and titles (warm graphite / warm off-white). |
| `textSecondary` | `#64625E` | `#A6A39D` | Descriptions, metadata, inactive sidebar items. |
| `textTertiary` | `#85827C` | `#807D78` | Icons, placeholders, timestamps, section headers. |
| `surfaceBase` | `#F6F5F3` | `#171615` | Main window canvas backdrop. |
| `surfaceCard` | `#FFFFFF` | `#1E1D1C` | Flat cards, sidebars, lists, and sheets. |
| `surfaceRaised` | `#FFFFFF` | `#2B2A28` | Menus, popovers, segmented active thumbs, toasts. |
| `surfaceCardHover` | `#F4F2EF` | `#2A2927` | Hovered or highlighted rows inside cards. |
| `fillSecondary` | `#EFEDEA` | `#282725` | Secondary/soft buttons, selected sidebar pills, search fields, tracks, task pods. |
| `fillSecondaryHover` | `#E8E6E2` | `#2F2E2C` | Hover fill for secondary controls. |
| `fillSecondaryPressed` | `#DFDCD8` | `#373533` | Pressed fill for secondary controls. |
| `borderSubtle` | `#E6E3DF` | `#302F2D` | Card `0.5pt` hairlines, dividers, sidebar separator. |
| `borderStrong` | `#D5D2CD` | `#3D3B38` | Control outlines (secondary buttons, keycaps, focused strokes). |
| `actionPrimary` | `#353431` | `#ECEAE6` | Single primary CTA and focused ring (hover: `#42403D`/`#F6F4F1`, pressed: `#2A2927`/`#D8D5D0`). |
| `onActionPrimary` | `#FFFFFF` | `#171615` | Foreground text/icon on `actionPrimary`. |
| `actionDestructive` | `#D1312A` | `#D9372D` | Destructive confirm actions with white foreground (hover: `#BC2B25`/`#E2453B`, pressed: `#A92620`/`#C4302A`). |
| `statusSafeText` / `Fill` | `#1F7A35` / `#E6F4EA` | `#5FD36B` / `#1B2E22` | Success, ready, verified states. |
| `statusCheckText` / `Fill` | `#8A5300` / `#FAEEDA` | `#F2B84B` / `#332910` | Warnings, pending approvals, attention states. |
| `statusDangerText` / `Fill` | `#B4302A` / `#FBE8E5` | `#F47468` / `#321B19` | Errors, locked/failed states. |
| `statusInfoText` / `Fill` | `#1E6BB8` / `#EBF4FC` | `#6CB4EE` / `#172736` | Informational accents and badges. |
| `statusNeutralText` / `Fill` | `#5A5853` / `#EFEDEA` | `#A9A6A0` / `#282725` | Neutral badges and chips. |
| `scrim` | `black @ 38%` | `black @ 38%` | Modal dimming scrim. |

**Charts (`PrismColors.Chart` — Okabe–Ito high-contrast hues):**
`sky` (`#56B4E9`/`#6CC3F0`), `blue` (`#0072B2`/`#3A94D0`), `amber` (`#E69F00`/`#F0B020`), `vermillion` (`#D55E00`/`#E8772A`), `purple` (`#CC79A7`/`#DA93BA`), `green` (`#009E73`/`#3BB896`), `neutral` (`#8C8983`/`#A8A49D`), `track` (`#DAD7D2`/`#3A3835`).

## Radius, Spacing & Typography

### `PrismRadius`
- `xs`: `4pt` (keycaps, compact badges, brand icon clip)
- `sm`: `6pt` (small icon badges, tool/filter chips)
- `md`: `8pt` (sidebar rows, toolbar icon buttons)
- `lg`: `14pt` (primary cards, `PrismStageCard`, floating panels, toasts)
- `xl`: `18pt` (large outer containers)

### `PrismSpacing`
- `xxxSmall`: `2pt` · `xxSmall`: `4pt` · `xxSmallPlus`: `6pt` · `xSmall`: `8pt`
- `small`: `12pt` · `medium`: `16pt` · `large`: `24pt` · `xLarge`: `32pt`

### `PrismTypography`
- `display`: `56pt bold rounded` · `displaySmall`: `36pt bold rounded`
- `title`: `24pt semibold` · `pageTitle`: `20pt semibold` · `sectionTitle`: `15pt semibold`
- `headline`: `13pt semibold` · `body`: `13pt regular` · `rowTitle`: `13pt medium`
- `callout`: `12pt regular` · `metadata`: `11pt regular` · `metadataEmphasis`: `11pt medium` · `micro`: `10pt semibold`
- `numbers(_ size: CGFloat = 12, weight: Font.Weight = .medium)`: SF Rounded with `.monospacedDigit()` for metrics, sizes, ratios, and percentages.
- `monospaced(_ size: CGFloat = 11.5, weight: Font.Weight = .regular)`: Monospace for paths, URLs, and PINs.

### `PrismLayout`
- `sidebarWidth`: `232pt` · `trafficLightClearance`: `40pt` · `topBarHeight`: `48pt`
- `canvasPadding`: `20pt` · `stageCornerRadius`: `PrismRadius.lg` (`14pt`)
- `sidebarRowCornerRadius`: `PrismRadius.md` (`8pt`) · `inspectorWidth`: `320pt` (inline >= `980pt`)

## Core Components & Patterns

### Buttons: `.buttonStyle(.prism(...))`
`PrismActionButtonStyle` renders capsule pill buttons with zero `@State`:
```swift
.buttonStyle(.prism(_ role: Role = .secondary, size: Size = .regular, width: Width = .fit))
```
- **Roles:** `.primary` (`actionPrimary` / `onActionPrimary`), `.secondary` (`fillSecondary` + `1pt borderStrong`), `.destructive` (`actionDestructive` + white text), `.quiet` (clear rest, `fillSecondaryHover` hover), `.soft` (`fillSecondary` without border).
- **Sizes:** `.small` (`24pt` height, `10pt` pad, `12pt` semibold), `.regular` (`30pt` height, `14pt` pad, `13pt` semibold), `.large` (`38pt` height, `20pt` pad, `15pt` semibold).
- **Widths:** `.fit`, `.fill`, `.fixed(CGFloat)`, `.square` (circular icon button matching `size` height).
- Disabled controls render at `0.45` opacity. Keep at most one `.primary` CTA per bar/section.

### Flat Cards (No Drop Shadows)
- Cards and `PrismStageCard` use `PrismColors.surfaceCard` fill on `PrismColors.surfaceBase` canvas with a `0.5pt` `PrismColors.borderSubtle` stroke (or `1pt` on standalone floating toasts/panels).
- Do not add drop shadows or specular top-lit linear gradient rims on cards. Use `0.5pt` `PrismColors.borderSubtle` hairlines (`SettingsCardDivider`) inside cards instead of nested card boxes.

### Borderless Page Headers
- Workspace and Settings headers sit directly on `surfaceBase` with no background bar or bottom divider rule: `PrismTypography.pageTitle` + concise count/subtitle + optional `.prism(.primary)` pill action.

### Monochrome `PrismSidebarRow`
- Solid `PrismColors.surfaceCard` sidebar rail separated from the canvas by a `1pt` `PrismColors.borderSubtle` divider, topped by `PrismBrandMark` with `PrismLayout.trafficLightClearance`.
- `PrismSidebarRow` uses monochrome SF Symbols (no colored squircle `IconBadge` squares or bright blue selection bars): selected rows use `PrismColors.fillSecondary` with `textPrimary` semibold text/icon; hovered rows use `PrismColors.surfaceCardHover`; resting rows use `textSecondary`.

### Floating Panels & Palettes
- `ClipboardPalette` and `FileSearchPalette` map every surface, row, chip, keycap, and divider to `PrismColors` (`actionPrimary` / `onActionPrimary` for active tool and chip states, flat `borderSubtle` hairlines instead of harsh rim gradients).
- Popovers and utility panels (`SyncFileToast`, `TranslationPanel`, `RightClickTranslatePill`, `PhoneShareSheetView`) use `surfaceBase` / `surfaceCard` + `borderSubtle`, `.prism(...)` buttons, and semantic `PrismColors` status colors.

### Search Fields & Badges
- `PrismSearchField`: capsule `fillSecondary` with `1pt` stroke (`actionPrimary` when focused, `borderSubtle` otherwise).
- `PrismBadgePill`: `PrismRadius.sm` rounded badge using semantic `status*Fill` / `status*Text` pairs.

## Implementation Rules

1. **Zero `@State` rule:** The app builds with Xcode Command Line Tools only (no SwiftUI macro plugin). Never add `@State` in SwiftUI views—use `HoverReader`, `@StateObject` + `ObservableObject`, or `@Binding`.
2. **Tabular numerals:** Always apply `.monospacedDigit()` (or `PrismTypography.numbers(...)`) to sizes, speeds, ratios, and percentages.
3. **SPDX header & l10n:** Keep `// SPDX-License-Identifier: MIT` on line 1 of every Swift file and run `scripts/check-l10n.py` after UI string changes.
4. **No nested glass / harsh gradients:** Prefer flat Warm Graphite tokens and `borderSubtle` hairlines across both Light and Dark modes; preserve all geometry constants validated by layout tests.
