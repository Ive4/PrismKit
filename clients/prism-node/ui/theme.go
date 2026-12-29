// SPDX-License-Identifier: MIT
package main

import (
	"image"
	"image/color"
	"math"
	"sync"
	"time"

	"gioui.org/f32"
	"gioui.org/font"
	"gioui.org/io/pointer"
	"gioui.org/layout"
	"gioui.org/op/clip"
	"gioui.org/op/paint"
	"gioui.org/text"
	"gioui.org/unit"
	"gioui.org/widget"
	"gioui.org/widget/material"
)

// Palette mirrors PrismKit's Warm Graphite tokens in DESIGN.md.
type Palette struct {
	IsDark               bool
	TextPrimary          color.NRGBA
	TextSecondary        color.NRGBA
	TextTertiary         color.NRGBA
	SurfaceBase          color.NRGBA
	SurfaceCard          color.NRGBA
	SurfaceCardHover     color.NRGBA
	SurfaceRaised        color.NRGBA
	FillSecondary        color.NRGBA
	FillSecondaryHov     color.NRGBA
	FillSecondaryPressed color.NRGBA
	BorderSubtle         color.NRGBA
	BorderStrong         color.NRGBA
	ActionPrimary        color.NRGBA
	ActionPrimaryHover   color.NRGBA
	ActionPrimaryPressed color.NRGBA
	OnActionPrimary      color.NRGBA
	ActionDestructive    color.NRGBA
	ActionDestructiveHov color.NRGBA
	StatusSafeText       color.NRGBA
	StatusSafeFill       color.NRGBA
	StatusCheckText      color.NRGBA
	StatusCheckFill      color.NRGBA
	StatusDangerText     color.NRGBA
	StatusDangerFill     color.NRGBA
	StatusInfoText       color.NRGBA
	StatusInfoFill       color.NRGBA
	StatusNeutralText    color.NRGBA
	StatusNeutralFill    color.NRGBA
	ActivityBar          color.NRGBA
	SwitchOnTrack        color.NRGBA
	SelectionColor       color.NRGBA
	SegActiveBorder      color.NRGBA
	ScrollIndicator      color.NRGBA
	ScrollHover          color.NRGBA
}

func rgb(hex uint32) color.NRGBA {
	return color.NRGBA{
		R: uint8((hex >> 16) & 0xFF),
		G: uint8((hex >> 8) & 0xFF),
		B: uint8(hex & 0xFF),
		A: 0xFF,
	}
}

func rgba(hex uint32, a uint8) color.NRGBA {
	return color.NRGBA{
		R: uint8((hex >> 16) & 0xFF),
		G: uint8((hex >> 8) & 0xFF),
		B: uint8(hex & 0xFF),
		A: a,
	}
}

func withAlpha(c color.NRGBA, a uint8) color.NRGBA {
	c.A = a
	return c
}

var lightPalette = Palette{
	IsDark:               false,
	TextPrimary:          rgb(0x2E2D2B),
	TextSecondary:        rgb(0x64625E),
	TextTertiary:         rgb(0x85827C),
	SurfaceBase:          rgb(0xF6F5F3),
	SurfaceCard:          rgb(0xFFFFFF),
	SurfaceCardHover:     rgb(0xF4F2EF),
	SurfaceRaised:        rgb(0xFFFFFF),
	FillSecondary:        rgb(0xEFEDEA),
	FillSecondaryHov:     rgb(0xE8E6E2),
	FillSecondaryPressed: rgb(0xDFDCD8),
	BorderSubtle:         rgb(0xE6E3DF),
	BorderStrong:         rgb(0xD5D2CD),
	ActionPrimary:        rgb(0x353431),
	ActionPrimaryHover:   rgb(0x42403D),
	ActionPrimaryPressed: rgb(0x2A2927),
	OnActionPrimary:      rgb(0xFFFFFF),
	ActionDestructive:    rgb(0xD1312A),
	ActionDestructiveHov: rgb(0xBC2B25),
	StatusSafeText:       rgb(0x1F7A35),
	StatusSafeFill:       rgb(0xE6F4EA),
	StatusCheckText:      rgb(0x8A5300),
	StatusCheckFill:      rgb(0xFAEEDA),
	StatusDangerText:     rgb(0xB4302A),
	StatusDangerFill:     rgb(0xFBE8E5),
	StatusInfoText:       rgb(0x1E6BB8),
	StatusInfoFill:       rgb(0xEBF4FC),
	StatusNeutralText:    rgb(0x5A5853),
	StatusNeutralFill:    rgb(0xEFEDEA),
	ActivityBar:          rgba(0x2E2D2B, 0x38),
	SwitchOnTrack:        rgb(0x1F7A35),
	SelectionColor:       rgba(0x353431, 0x2E),
	SegActiveBorder:      rgba(0xD5D2CD, 0xA0),
	ScrollIndicator:      rgba(0x85827C, 0x55),
	ScrollHover:          rgba(0x64625E, 0x99),
}

var darkPalette = Palette{
	IsDark:               true,
	TextPrimary:          rgb(0xECEAE6),
	TextSecondary:        rgb(0xA6A39D),
	TextTertiary:         rgb(0x807D78),
	SurfaceBase:          rgb(0x171615),
	SurfaceCard:          rgb(0x1E1D1C),
	SurfaceCardHover:     rgb(0x2A2927),
	SurfaceRaised:        rgb(0x2B2A28),
	FillSecondary:        rgb(0x282725),
	FillSecondaryHov:     rgb(0x2F2E2C),
	FillSecondaryPressed: rgb(0x373533),
	BorderSubtle:         rgb(0x302F2D),
	BorderStrong:         rgb(0x3D3B38),
	ActionPrimary:        rgb(0xECEAE6),
	ActionPrimaryHover:   rgb(0xF6F4F1),
	ActionPrimaryPressed: rgb(0xD8D5D0),
	OnActionPrimary:      rgb(0x171615),
	ActionDestructive:    rgb(0xD9372D),
	ActionDestructiveHov: rgb(0xE2453B),
	StatusSafeText:       rgb(0x5FD36B),
	StatusSafeFill:       rgb(0x1B2E22),
	StatusCheckText:      rgb(0xF2B84B),
	StatusCheckFill:      rgb(0x332910),
	StatusDangerText:     rgb(0xF47468),
	StatusDangerFill:     rgb(0x321B19),
	StatusInfoText:       rgb(0x6CB4EE),
	StatusInfoFill:       rgb(0x172736),
	StatusNeutralText:    rgb(0xA9A6A0),
	StatusNeutralFill:    rgb(0x282725),
	ActivityBar:          rgba(0xECEAE6, 0x45),
	SwitchOnTrack:        rgb(0x2F9E4A),
	SelectionColor:       rgba(0xECEAE6, 0x32),
	SegActiveBorder:      rgb(0x302F2D),
	ScrollIndicator:      rgba(0xA6A39D, 0x48),
	ScrollHover:          rgba(0xA6A39D, 0x88),
}

func syncThemePalette(th *material.Theme, p Palette) {
	if th == nil {
		return
	}
	th.Face = uiTypeface
	th.Palette.Bg = p.SurfaceBase
	th.Palette.Fg = p.TextPrimary
	th.Palette.ContrastBg = p.ActionPrimary
	th.Palette.ContrastFg = p.OnActionPrimary
}

func resolvePalette(mode string) Palette {
	switch mode {
	case "dark":
		return darkPalette
	case "light":
		return lightPalette
	default:
		if detectSystemDarkMode() {
			return darkPalette
		}
		return lightPalette
	}
}

const systemDarkModeTTL = 3 * time.Second

type darkModeCacheState struct {
	mu          sync.Mutex
	initialized bool
	value       bool
	checkedAt   time.Time
	refreshing  bool
	probeFn     func() bool
	fastProbe   bool
}

var sysDarkCache = darkModeCacheState{
	probeFn:   detectSystemDarkModeUncached,
	fastProbe: isFastSystemDarkMode(),
}

func detectSystemDarkMode() bool {
	now := time.Now()
	sysDarkCache.mu.Lock()
	if sysDarkCache.initialized && now.Sub(sysDarkCache.checkedAt) < systemDarkModeTTL {
		v := sysDarkCache.value
		sysDarkCache.mu.Unlock()
		return v
	}
	probe := sysDarkCache.probeFn
	fast := sysDarkCache.fastProbe
	if !sysDarkCache.initialized || fast {
		sysDarkCache.mu.Unlock()
		v := probe()
		sysDarkCache.mu.Lock()
		sysDarkCache.value = v
		sysDarkCache.initialized = true
		sysDarkCache.checkedAt = time.Now()
		sysDarkCache.mu.Unlock()
		return v
	}
	// Slow non-Windows probe: return cached value immediately and refresh asynchronously.
	cached := sysDarkCache.value
	if !sysDarkCache.refreshing {
		sysDarkCache.refreshing = true
		sysDarkCache.mu.Unlock()
		go func() {
			v := probe()
			sysDarkCache.mu.Lock()
			sysDarkCache.value = v
			sysDarkCache.checkedAt = time.Now()
			sysDarkCache.refreshing = false
			sysDarkCache.mu.Unlock()
		}()
		return cached
	}
	sysDarkCache.mu.Unlock()
	return cached
}

type buttonRole int

const (
	rolePrimary buttonRole = iota
	roleSecondary
	roleSoft
	roleQuiet
	roleDestructive
	roleQuietDestructive
)

func fillRoundedRect(gtx layout.Context, size image.Point, radiusDp unit.Dp, fill color.NRGBA) {
	if size.X <= 0 || size.Y <= 0 {
		return
	}
	r := gtx.Dp(radiusDp)
	if r*2 > size.X {
		r = size.X / 2
	}
	if r*2 > size.Y {
		r = size.Y / 2
	}
	rr := clip.UniformRRect(image.Rectangle{Max: size}, r)
	defer rr.Push(gtx.Ops).Pop()
	paint.ColorOp{Color: fill}.Add(gtx.Ops)
	paint.PaintOp{}.Add(gtx.Ops)
}

func buildInsetRRectPath(p *clip.Path, x, y, w, h, r float32) {
	if r < 0 {
		r = 0
	}
	if r > w/2 {
		r = w / 2
	}
	if r > h/2 {
		r = h / 2
	}
	if r <= 0.01 {
		p.MoveTo(f32.Pt(x, y))
		p.LineTo(f32.Pt(x+w, y))
		p.LineTo(f32.Pt(x+w, y+h))
		p.LineTo(f32.Pt(x, y+h))
		p.Close()
		return
	}
	const k = 0.55228475
	p.MoveTo(f32.Pt(x+r, y))
	p.LineTo(f32.Pt(x+w-r, y))
	p.CubeTo(f32.Pt(x+w-r+r*k, y), f32.Pt(x+w, y+r-r*k), f32.Pt(x+w, y+r))
	p.LineTo(f32.Pt(x+w, y+h-r))
	p.CubeTo(f32.Pt(x+w, y+h-r+r*k), f32.Pt(x+w-r+r*k, y+h), f32.Pt(x+w-r, y+h))
	p.LineTo(f32.Pt(x+r, y+h))
	p.CubeTo(f32.Pt(x+r-r*k, y+h), f32.Pt(x, y+h-r+r*k), f32.Pt(x, y+h-r))
	p.LineTo(f32.Pt(x, y+r))
	p.CubeTo(f32.Pt(x, y+r-r*k), f32.Pt(x+r-r*k, y), f32.Pt(x+r, y))
	p.Close()
}

// strokeRoundedRect strokes an inset border matching SwiftUI's .strokeBorder so
// borders never clip unevenly on top/left edges.
func strokeRoundedRect(gtx layout.Context, size image.Point, radiusDp unit.Dp, strokeColor color.NRGBA, widthDp float32) {
	if size.X <= 0 || size.Y <= 0 || strokeColor.A == 0 {
		return
	}
	px := float32(math.Max(1.0, float64(widthDp)*float64(gtx.Metric.PxPerDp)))
	half := px / 2
	w := float32(size.X) - px
	h := float32(size.Y) - px
	if w <= 0 || h <= 0 {
		return
	}
	r := float32(radiusDp)*gtx.Metric.PxPerDp - half
	var path clip.Path
	path.Begin(gtx.Ops)
	buildInsetRRectPath(&path, half, half, w, h, r)
	paint.FillShape(gtx.Ops, strokeColor, clip.Stroke{Path: path.End(), Width: px}.Op())
}

func drawScrollList(gtx layout.Context, th *material.Theme, p Palette, list *widget.List, length int, elem layout.ListElement) layout.Dimensions {
	l := material.List(th, list)
	l.AnchorStrategy = material.Overlay
	l.ScrollbarStyle.Track = material.ScrollTrackStyle{
		MajorPadding: 4,
		MinorPadding: 2,
		Color:        color.NRGBA{},
	}
	l.ScrollbarStyle.Indicator = material.ScrollIndicatorStyle{
		MajorMinLen:  28,
		MinorWidth:   5,
		CornerRadius: 2.5,
		Color:        p.ScrollIndicator,
		HoverColor:   p.ScrollHover,
	}
	return l.Layout(gtx, length, elem)
}

func drawCard(gtx layout.Context, p Palette, radiusDp unit.Dp, content layout.Widget) layout.Dimensions {
	return layout.Background{}.Layout(gtx,
		func(gtx layout.Context) layout.Dimensions {
			sz := gtx.Constraints.Min
			fillRoundedRect(gtx, sz, radiusDp, p.SurfaceCard)
			strokeRoundedRect(gtx, sz, radiusDp, p.BorderSubtle, 0.5)
			return layout.Dimensions{Size: sz}
		},
		content,
	)
}

func drawSurfaceBox(gtx layout.Context, bg, border color.NRGBA, radiusDp unit.Dp, content layout.Widget) layout.Dimensions {
	return drawSurfaceBoxStroke(gtx, bg, border, 0.5, radiusDp, content)
}

func drawSurfaceBoxStroke(gtx layout.Context, bg, border color.NRGBA, borderDp float32, radiusDp unit.Dp, content layout.Widget) layout.Dimensions {
	return layout.Background{}.Layout(gtx,
		func(gtx layout.Context) layout.Dimensions {
			sz := gtx.Constraints.Min
			if bg.A > 0 {
				fillRoundedRect(gtx, sz, radiusDp, bg)
			}
			if border.A > 0 && borderDp > 0 {
				strokeRoundedRect(gtx, sz, radiusDp, border, borderDp)
			}
			return layout.Dimensions{Size: sz}
		},
		content,
	)
}

func drawFlexSpacer(gtx layout.Context) layout.Dimensions {
	return layout.Dimensions{Size: image.Pt(gtx.Constraints.Max.X, 0)}
}

func drawDivider(gtx layout.Context, p Palette) layout.Dimensions {
	sz := image.Pt(gtx.Constraints.Max.X, 1)
	fillRoundedRect(gtx, sz, 0, p.BorderSubtle)
	return layout.Dimensions{Size: sz}
}

func drawInsetDivider(gtx layout.Context, p Palette, insetDp unit.Dp) layout.Dimensions {
	return layout.Inset{Left: insetDp, Right: insetDp}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		return drawDivider(gtx, p)
	})
}

func drawDot(gtx layout.Context, diameterDp unit.Dp, col color.NRGBA) layout.Dimensions {
	d := gtx.Dp(diameterDp)
	sz := image.Pt(d, d)
	fillRoundedRect(gtx, sz, diameterDp/2, col)
	return layout.Dimensions{Size: sz}
}

func drawHaloDot(gtx layout.Context, dotDp, haloDp unit.Dp, dotCol, haloCol color.NRGBA) layout.Dimensions {
	h := gtx.Dp(haloDp)
	sz := image.Pt(h, h)
	return layout.Stack{Alignment: layout.Center}.Layout(gtx,
		layout.Stacked(func(gtx layout.Context) layout.Dimensions {
			fillRoundedRect(gtx, sz, haloDp/2, haloCol)
			return layout.Dimensions{Size: sz}
		}),
		layout.Stacked(func(gtx layout.Context) layout.Dimensions {
			return drawDot(gtx, dotDp, dotCol)
		}),
	)
}

func drawBrandBadge(gtx layout.Context, p Palette, sizeDp unit.Dp) layout.Dimensions {
	px := gtx.Dp(sizeDp)
	sz := image.Pt(px, px)
	fillRoundedRect(gtx, sz, 7, p.ActionPrimary)
	iconDp := sizeDp * 0.61
	return layout.Stack{Alignment: layout.Center}.Layout(gtx,
		layout.Stacked(func(gtx layout.Context) layout.Dimensions {
			return layout.Dimensions{Size: sz}
		}),
		layout.Stacked(func(gtx layout.Context) layout.Dimensions {
			return drawVecIcon(gtx, iconPrism, iconDp, p.OnActionPrimary)
		}),
	)
}

func drawProgressBar(gtx layout.Context, p Palette, fraction float32, heightDp unit.Dp, fillCol color.NRGBA) layout.Dimensions {
	if fraction < 0 {
		fraction = 0
	}
	if fraction > 1 {
		fraction = 1
	}
	h := gtx.Dp(heightDp)
	w := gtx.Constraints.Max.X
	if w <= 0 {
		w = gtx.Constraints.Min.X
	}
	fillRoundedRect(gtx, image.Pt(w, h), heightDp/2, p.FillSecondary)
	if fraction > 0 {
		fw := int(float32(w) * fraction)
		minW := gtx.Dp(8)
		if h > minW {
			minW = h
		}
		if fw < minW {
			fw = minW
		}
		if fw > w {
			fw = w
		}
		fillRoundedRect(gtx, image.Pt(fw, h), heightDp/2, fillCol)
	}
	return layout.Dimensions{Size: image.Pt(w, h)}
}

func drawLabel(gtx layout.Context, th *material.Theme, text string, size unit.Sp, weight font.Weight, col color.NRGBA) layout.Dimensions {
	lbl := material.Label(th, size, text)
	lbl.Color = col
	lbl.Font.Typeface = uiTypeface
	lbl.Font.Weight = weight
	return lbl.Layout(gtx)
}

func drawSingleLineLabel(gtx layout.Context, th *material.Theme, text string, size unit.Sp, weight font.Weight, col color.NRGBA) layout.Dimensions {
	lbl := material.Label(th, size, text)
	lbl.Color = col
	lbl.Font.Typeface = uiTypeface
	lbl.Font.Weight = weight
	lbl.MaxLines = 1
	lbl.Truncator = "…"
	return lbl.Layout(gtx)
}

func drawMonoLabel(gtx layout.Context, th *material.Theme, text string, size unit.Sp, weight font.Weight, col color.NRGBA) layout.Dimensions {
	lbl := material.Label(th, size, text)
	lbl.Color = col
	lbl.Font.Typeface = monoTypeface
	lbl.Font.Weight = weight
	return lbl.Layout(gtx)
}

func drawSingleLineMono(gtx layout.Context, th *material.Theme, text string, size unit.Sp, weight font.Weight, col color.NRGBA) layout.Dimensions {
	lbl := material.Label(th, size, text)
	lbl.Color = col
	lbl.Font.Typeface = monoTypeface
	lbl.Font.Weight = weight
	lbl.MaxLines = 1
	lbl.Truncator = "…"
	return lbl.Layout(gtx)
}

func drawBodyLabel(gtx layout.Context, th *material.Theme, text string, size unit.Sp, weight font.Weight, col color.NRGBA, lineHeightScale float32, maxLines int) layout.Dimensions {
	lbl := material.Label(th, size, text)
	lbl.Color = col
	lbl.Font.Typeface = uiTypeface
	lbl.Font.Weight = weight
	if lineHeightScale > 0 {
		lbl.LineHeightScale = lineHeightScale
	}
	if maxLines > 0 {
		lbl.MaxLines = maxLines
		lbl.Truncator = "…"
	}
	return lbl.Layout(gtx)
}

func drawPillButton(gtx layout.Context, th *material.Theme, p Palette, btn *widget.Clickable, text string, role buttonRole, small bool) layout.Dimensions {
	return drawIconPillButton(gtx, th, p, btn, iconNone, text, role, small)
}

func drawIconPillButton(gtx layout.Context, th *material.Theme, p Palette, btn *widget.Clickable, icon vecIcon, text string, role buttonRole, small bool) layout.Dimensions {
	hDp := unit.Dp(32)
	if small {
		hDp = unit.Dp(26)
	}
	return drawIconPillButtonH(gtx, th, p, btn, icon, text, role, small, hDp)
}

func drawIconPillButtonH(gtx layout.Context, th *material.Theme, p Palette, btn *widget.Clickable, icon vecIcon, text string, role buttonRole, small bool, heightDp unit.Dp) layout.Dimensions {
	bg, fg, border := p.FillSecondary, p.TextPrimary, p.BorderStrong
	borderDp := float32(0.5)
	switch role {
	case rolePrimary:
		bg, fg, borderDp = p.ActionPrimary, p.OnActionPrimary, 0
	case roleSoft:
		bg, fg, border, borderDp = p.FillSecondary, p.TextPrimary, p.BorderSubtle, 0.5
	case roleQuiet:
		bg, fg, borderDp = color.NRGBA{}, p.TextSecondary, 0
	case roleDestructive:
		bg, fg, borderDp = p.ActionDestructive, rgb(0xFFFFFF), 0
	case roleQuietDestructive:
		bg, fg, borderDp = color.NRGBA{}, p.StatusDangerText, 0
	}
	if btn.Pressed() {
		switch role {
		case rolePrimary:
			bg = p.ActionPrimaryPressed
		case roleSecondary, roleSoft, roleQuiet:
			bg = p.FillSecondaryPressed
		case roleDestructive:
			bg = p.ActionDestructiveHov
		case roleQuietDestructive:
			bg = p.StatusDangerFill
		}
	} else if btn.Hovered() {
		switch role {
		case rolePrimary:
			bg = p.ActionPrimaryHover
		case roleSecondary, roleSoft, roleQuiet:
			bg = p.FillSecondaryHov
			if role == roleQuiet {
				fg = p.TextPrimary
			}
		case roleDestructive:
			bg = p.ActionDestructiveHov
		case roleQuietDestructive:
			bg = p.StatusDangerFill
		}
	}
	padH := unit.Dp(15)
	fontSize := unit.Sp(12.5)
	iconSize := unit.Dp(13.5)
	if small {
		padH = unit.Dp(11)
		fontSize = unit.Sp(11.5)
		iconSize = unit.Dp(12.5)
	}
	if heightDp <= 22 {
		padH = unit.Dp(8)
		fontSize = unit.Sp(11)
		iconSize = unit.Dp(11.5)
	}
	hPx := gtx.Dp(heightDp)
	gtx.Constraints.Min.Y = 0
	return btn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		if btn.Hovered() {
			pointer.CursorPointer.Add(gtx.Ops)
		}
		gtx.Constraints.Min.Y = hPx
		gtx.Constraints.Max.Y = hPx
		return layout.Background{}.Layout(gtx,
			func(gtx layout.Context) layout.Dimensions {
				sz := gtx.Constraints.Min
				if bg.A > 0 {
					fillRoundedRect(gtx, sz, heightDp/2, bg)
				}
				if borderDp > 0 {
					strokeRoundedRect(gtx, sz, heightDp/2, border, borderDp)
				}
				return layout.Dimensions{Size: sz}
			},
			func(gtx layout.Context) layout.Dimensions {
				gtx.Constraints.Min.Y = hPx
				gtx.Constraints.Max.Y = hPx
				return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: padH, Right: padH}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						if icon == iconNone {
							return drawLabel(gtx, th, text, fontSize, font.SemiBold, fg)
						}
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Right: unit.Dp(5)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawVecIcon(gtx, icon, iconSize, fg)
								})
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawLabel(gtx, th, text, fontSize, font.SemiBold, fg)
							}),
						)
					})
				})
			},
		)
	})
}

func drawBadgePill(gtx layout.Context, th *material.Theme, p Palette, text string, bg, fg color.NRGBA) layout.Dimensions {
	return drawBadgePillIcon(gtx, th, p, iconNone, text, bg, fg, false)
}

func drawBadgePillMono(gtx layout.Context, th *material.Theme, p Palette, text string, bg, fg color.NRGBA, mono bool) layout.Dimensions {
	return drawBadgePillIcon(gtx, th, p, iconNone, text, bg, fg, mono)
}

func drawBadgePillIcon(gtx layout.Context, th *material.Theme, p Palette, icon vecIcon, text string, bg, fg color.NRGBA, mono bool) layout.Dimensions {
	border := withAlpha(fg, 0x38)
	if bg == p.StatusNeutralFill || bg == p.FillSecondary {
		border = p.BorderSubtle
	}
	// Reset minimum constraints so badges always hug their content even inside vertical Flex.
	gtx.Constraints.Min = image.Point{}
	return drawSurfaceBoxStroke(gtx, bg, border, 0.5, 6, func(gtx layout.Context) layout.Dimensions {
		return layout.Inset{Left: unit.Dp(6), Right: unit.Dp(6), Top: unit.Dp(2.5), Bottom: unit.Dp(2.5)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			renderTxt := func(gtx layout.Context) layout.Dimensions {
				if mono {
					return drawSingleLineMono(gtx, th, text, 10.5, font.Medium, fg)
				}
				return drawSingleLineLabel(gtx, th, text, 10.5, font.Medium, fg)
			}
			if icon == iconNone {
				return renderTxt(gtx)
			}
			return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Right: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return drawVecIcon(gtx, icon, 10, fg)
					})
				}),
				layout.Rigid(renderTxt),
			)
		})
	})
}

// drawSegmentedControl renders a macOS-style 8dp outer / 6dp inner segmented control.
func drawSegmentedControl(gtx layout.Context, th *material.Theme, p Palette, btns []*widget.Clickable, labels []string, activeIdx int) layout.Dimensions {
	return drawSegmentedControlH(gtx, th, p, btns, labels, activeIdx, 28)
}

func drawSegmentedControlH(gtx layout.Context, th *material.Theme, p Palette, btns []*widget.Clickable, labels []string, activeIdx int, heightDp unit.Dp) layout.Dimensions {
	hPx := gtx.Dp(heightDp)
	innerH := gtx.Dp(heightDp - 6)
	gtx.Constraints.Min = image.Point{}
	gtx.Constraints.Max.Y = hPx
	return drawSurfaceBoxStroke(gtx, p.FillSecondary, p.BorderSubtle, 0.5, 8, func(gtx layout.Context) layout.Dimensions {
		gtx.Constraints.Min.Y = hPx
		gtx.Constraints.Max.Y = hPx
		return layout.UniformInset(unit.Dp(3)).Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			children := make([]layout.FlexChild, 0, len(labels)*2)
			for i, lbl := range labels {
				if i > 0 {
					children = append(children, layout.Rigid(layout.Spacer{Width: 2}.Layout))
				}
				i, lbl := i, lbl
				selected := i == activeIdx
				b := btns[i]
				children = append(children, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return b.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						if b.Hovered() {
							pointer.CursorPointer.Add(gtx.Ops)
						}
						bg, border, fg, wt := color.NRGBA{}, color.NRGBA{}, p.TextSecondary, font.Medium
						borderDp := float32(0)
						if selected {
							bg = p.SurfaceRaised
							border = p.SegActiveBorder
							borderDp = 0.5
							fg = p.TextPrimary
							wt = font.SemiBold
						} else if b.Hovered() {
							fg = p.TextPrimary
						}
						return drawSurfaceBoxStroke(gtx, bg, border, borderDp, 6, func(gtx layout.Context) layout.Dimensions {
							gtx.Constraints.Min.Y = innerH
							return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Left: unit.Dp(11), Right: unit.Dp(11)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawLabel(gtx, th, lbl, 11.5, wt, fg)
								})
							})
						})
					})
				}))
			}
			return layout.Flex{Axis: layout.Horizontal, Alignment: layout.Middle}.Layout(gtx, children...)
		})
	})
}

func drawSearchField(gtx layout.Context, th *material.Theme, p Palette, ed *widget.Editor, clearBtn *widget.Clickable, hint string) layout.Dimensions {
	ed.SingleLine = true
	focused := gtx.Focused(ed)
	border := p.BorderSubtle
	widthDp := float32(1)
	if focused {
		border = p.ActionPrimary
		widthDp = 1.25
	}
	hPx := gtx.Dp(32)
	gtx.Constraints.Min.Y = hPx
	gtx.Constraints.Max.Y = hPx
	return drawSurfaceBoxStroke(gtx, p.FillSecondary, border, widthDp, 16, func(gtx layout.Context) layout.Dimensions {
		gtx.Constraints.Min.Y = hPx
		gtx.Constraints.Max.Y = hPx
		return layout.W.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			gtx.Constraints.Min.Y = 0
			return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						col := p.TextTertiary
						if focused {
							col = p.TextPrimary
						}
						return layout.Inset{Right: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return drawVecIcon(gtx, iconSearch, 13.5, col)
						})
					}),
					layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
						e := material.Editor(th, ed, hint)
						e.Font.Typeface = uiTypeface
						e.Color = p.TextPrimary
						e.HintColor = p.TextTertiary
						e.SelectionColor = p.SelectionColor
						e.TextSize = 12.5
						e.LineHeightScale = 1.0
						return e.Layout(gtx)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						if clearBtn == nil || ed.Text() == "" {
							return layout.Dimensions{}
						}
						return clearBtn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							if clearBtn.Hovered() {
								pointer.CursorPointer.Add(gtx.Ops)
							}
							bg := p.BorderSubtle
							if clearBtn.Hovered() {
								bg = p.BorderStrong
							}
							return drawSurfaceBoxStroke(gtx, bg, color.NRGBA{}, 0, 999, func(gtx layout.Context) layout.Dimensions {
								return layout.UniformInset(unit.Dp(3)).Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawVecIcon(gtx, iconClose, 10, p.TextSecondary)
								})
							})
						})
					}),
				)
			})
		})
	})
}

func drawCheckboxTile(gtx layout.Context, th *material.Theme, p Palette, btn *widget.Clickable, label, countText string, checked bool) layout.Dimensions {
	bg := p.SurfaceBase
	border := p.BorderSubtle
	nameCol := p.TextSecondary
	if checked {
		bg = p.FillSecondary
		border = p.BorderStrong
		nameCol = p.TextPrimary
	}
	if btn.Hovered() {
		bg = p.FillSecondaryHov
	}
	return btn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		if btn.Hovered() {
			pointer.CursorPointer.Add(gtx.Ops)
		}
		return drawSurfaceBoxStroke(gtx, bg, border, 0.5, 8, func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: unit.Dp(10), Right: unit.Dp(10), Top: unit.Dp(8), Bottom: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Right: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							boxSz := gtx.Dp(16)
							sz := image.Pt(boxSz, boxSz)
							if checked {
								return layout.Stack{Alignment: layout.Center}.Layout(gtx,
									layout.Stacked(func(gtx layout.Context) layout.Dimensions {
										fillRoundedRect(gtx, sz, 4, p.ActionPrimary)
										return layout.Dimensions{Size: sz}
									}),
									layout.Stacked(func(gtx layout.Context) layout.Dimensions {
										return drawVecIcon(gtx, iconCheck, 10.5, p.OnActionPrimary)
									}),
								)
							}
							fillRoundedRect(gtx, sz, 4, p.SurfaceCard)
							strokeRoundedRect(gtx, sz, 4, p.BorderStrong, 1.0)
							return layout.Dimensions{Size: sz}
						})
					}),
					layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
						return drawSingleLineLabel(gtx, th, label, 12, font.Medium, nameCol)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						if countText == "" {
							return layout.Dimensions{}
						}
						return drawLabel(gtx, th, countText, 10.5, font.Medium, p.TextTertiary)
					}),
				)
			})
		})
	})
}

func drawSwitch(gtx layout.Context, p Palette, btn *widget.Clickable, on bool) layout.Dimensions {
	w := gtx.Dp(36)
	h := gtx.Dp(20)
	knob := gtx.Dp(16)
	trackCol := p.BorderStrong
	if on {
		trackCol = p.SwitchOnTrack
	}
	if btn.Hovered() && !on {
		trackCol = p.TextTertiary
	}
	return btn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		if btn.Hovered() {
			pointer.CursorPointer.Add(gtx.Ops)
		}
		sz := image.Pt(w, h)
		fillRoundedRect(gtx, sz, 10, trackCol)
		pad := (h - knob) / 2
		knobX := pad
		if on {
			knobX = w - knob - pad
		}
		// Subtle 1px drop shadow beneath the white knob.
		shadowRect := image.Rect(knobX, pad+1, knobX+knob, pad+knob+1)
		paint.FillShape(gtx.Ops, rgba(0x000000, 0x1A), clip.UniformRRect(shadowRect, knob/2).Op(gtx.Ops))

		rect := image.Rect(knobX, pad, knobX+knob, pad+knob)
		rr := clip.UniformRRect(rect, knob/2)
		paint.FillShape(gtx.Ops, rgb(0xFFFFFF), rr.Op(gtx.Ops))
		return layout.Dimensions{Size: sz}
	})
}

func drawTextInput(gtx layout.Context, th *material.Theme, p Palette, ed *widget.Editor, hint string) layout.Dimensions {
	return drawTextInputStyled(gtx, th, p, ed, hint, uiTypeface)
}

func drawMonoTextInput(gtx layout.Context, th *material.Theme, p Palette, ed *widget.Editor, hint string) layout.Dimensions {
	return drawTextInputStyled(gtx, th, p, ed, hint, monoTypeface)
}

func drawTextInputStyled(gtx layout.Context, th *material.Theme, p Palette, ed *widget.Editor, hint string, face font.Typeface) layout.Dimensions {
	ed.SingleLine = true
	ed.Submit = true
	focused := gtx.Focused(ed)
	hPx := gtx.Dp(30)
	gtx.Constraints.Min.Y = hPx
	gtx.Constraints.Max.Y = hPx
	return layout.Background{}.Layout(gtx,
		func(gtx layout.Context) layout.Dimensions {
			sz := image.Pt(gtx.Constraints.Min.X, hPx)
			fillRoundedRect(gtx, sz, 8, p.SurfaceBase)
			border := p.BorderStrong
			widthDp := float32(1.0)
			if focused {
				border = p.ActionPrimary
				widthDp = 1.5
			}
			strokeRoundedRect(gtx, sz, 8, border, widthDp)
			return layout.Dimensions{Size: sz}
		},
		func(gtx layout.Context) layout.Dimensions {
			gtx.Constraints.Min.Y = hPx
			gtx.Constraints.Max.Y = hPx
			return layout.W.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				gtx.Constraints.Min.Y = 0
				return layout.Inset{Left: unit.Dp(10), Right: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					gtx.Constraints.Min.X = gtx.Constraints.Max.X
					e := material.Editor(th, ed, hint)
					e.Font.Typeface = face
					e.Color = p.TextPrimary
					e.HintColor = p.TextTertiary
					e.SelectionColor = p.SelectionColor
					e.TextSize = 12
					e.LineHeightScale = 1.0
					return e.Layout(gtx)
				})
			})
		},
	)
}

// drawIconSquareButton renders a 28x28dp square icon button matching Mac toolbar icon buttons.
func drawIconSquareButton(gtx layout.Context, p Palette, btn *widget.Clickable, icon vecIcon, active bool, showGreenBadge bool) layout.Dimensions {
	szPx := gtx.Dp(28)
	gtx.Constraints.Min = image.Point{}
	return btn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		if btn.Hovered() {
			pointer.CursorPointer.Add(gtx.Ops)
		}
		bg := color.NRGBA{}
		border := color.NRGBA{}
		borderDp := float32(0)
		fg := p.TextSecondary
		if active {
			bg = p.FillSecondary
			border = p.BorderStrong
			borderDp = 1.0
			fg = p.TextPrimary
		} else if btn.Pressed() {
			bg = p.FillSecondaryPressed
			fg = p.TextPrimary
		} else if btn.Hovered() {
			bg = p.FillSecondary
			fg = p.TextPrimary
		}
		sz := image.Pt(szPx, szPx)
		return layout.Stack{Alignment: layout.NE}.Layout(gtx,
			layout.Stacked(func(gtx layout.Context) layout.Dimensions {
				if bg.A > 0 {
					fillRoundedRect(gtx, sz, 8, bg)
				}
				if border.A > 0 && borderDp > 0 {
					strokeRoundedRect(gtx, sz, 8, border, borderDp)
				}
				gtx.Constraints.Min = sz
				gtx.Constraints.Max = sz
				return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return drawVecIcon(gtx, icon, 14, fg)
				})
			}),
			layout.Stacked(func(gtx layout.Context) layout.Dimensions {
				if !showGreenBadge {
					return layout.Dimensions{}
				}
				return layout.Inset{Top: unit.Dp(4), Right: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					ringPx := gtx.Dp(8)
					ringSz := image.Pt(ringPx, ringPx)
					return layout.Stack{Alignment: layout.Center}.Layout(gtx,
						layout.Stacked(func(gtx layout.Context) layout.Dimensions {
							fillRoundedRect(gtx, ringSz, 4, p.SurfaceCard)
							return layout.Dimensions{Size: ringSz}
						}),
						layout.Stacked(func(gtx layout.Context) layout.Dimensions {
							return drawDot(gtx, 6, p.StatusSafeText)
						}),
					)
				})
			}),
		)
	})
}

// drawSidebarFilterRow renders a 32dp sidebar navigation/filter row with optional trailing widget.
func drawSidebarFilterRow(gtx layout.Context, th *material.Theme, p Palette, btn *widget.Clickable, icon vecIcon, title string, selected bool, trailing layout.Widget) layout.Dimensions {
	hPx := gtx.Dp(32)
	gtx.Constraints.Min.Y = 0
	return btn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		if btn.Hovered() {
			pointer.CursorPointer.Add(gtx.Ops)
		}
		bg := color.NRGBA{}
		fg := p.TextSecondary
		iconCol := p.TextTertiary
		wt := font.Medium
		if selected {
			bg = p.FillSecondary
			fg = p.TextPrimary
			iconCol = p.TextPrimary
			wt = font.SemiBold
		} else if btn.Pressed() {
			bg = p.FillSecondaryPressed
			fg = p.TextPrimary
			iconCol = p.TextPrimary
		} else if btn.Hovered() {
			bg = p.SurfaceCardHover
			fg = p.TextPrimary
			iconCol = p.TextSecondary
		}
		gtx.Constraints.Min.X = gtx.Constraints.Max.X
		gtx.Constraints.Min.Y = hPx
		return drawSurfaceBoxStroke(gtx, bg, color.NRGBA{}, 0, 8, func(gtx layout.Context) layout.Dimensions {
			gtx.Constraints.Min.Y = hPx
			return layout.Inset{Left: unit.Dp(10), Right: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						if icon == iconNone {
							return layout.Dimensions{}
						}
						return layout.Inset{Right: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return drawVecIcon(gtx, icon, 14, iconCol)
						})
					}),
					layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
						return drawSingleLineLabel(gtx, th, title, 12.5, wt, fg)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						if trailing == nil {
							return layout.Dimensions{}
						}
						return layout.Inset{Left: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							gtx.Constraints.Min = image.Point{}
							return trailing(gtx)
						})
					}),
				)
			})
		})
	})
}

// drawCountPill renders a compact capsule counter badge (FillSecondary, 10.5sp semibold TextSecondary).
func drawCountPill(gtx layout.Context, th *material.Theme, p Palette, countText string) layout.Dimensions {
	gtx.Constraints.Min = image.Point{}
	return drawSurfaceBoxStroke(gtx, p.FillSecondary, p.BorderSubtle, 0.5, 999, func(gtx layout.Context) layout.Dimensions {
		return layout.Inset{Left: unit.Dp(6.5), Right: unit.Dp(6.5), Top: unit.Dp(1.5), Bottom: unit.Dp(1.5)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			return drawSingleLineLabel(gtx, th, countText, 10.5, font.SemiBold, p.TextSecondary)
		})
	})
}

// drawCapsuleSegmented renders a capsule-shaped segmented control with a raised active thumb.
func drawCapsuleSegmented(gtx layout.Context, th *material.Theme, p Palette, btns []*widget.Clickable, labels []string, activeIdx int, heightDp unit.Dp) layout.Dimensions {
	if heightDp <= 0 {
		heightDp = 28
	}
	hPx := gtx.Dp(heightDp)
	innerH := gtx.Dp(heightDp - 6)
	gtx.Constraints.Min = image.Point{}
	gtx.Constraints.Max.Y = hPx
	return drawSurfaceBoxStroke(gtx, p.FillSecondary, p.BorderSubtle, 0.5, heightDp/2, func(gtx layout.Context) layout.Dimensions {
		gtx.Constraints.Min.Y = hPx
		gtx.Constraints.Max.Y = hPx
		return layout.UniformInset(unit.Dp(3)).Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			children := make([]layout.FlexChild, 0, len(labels)*2)
			for i, lbl := range labels {
				if i > 0 {
					children = append(children, layout.Rigid(layout.Spacer{Width: 2}.Layout))
				}
				i, lbl := i, lbl
				selected := i == activeIdx
				b := btns[i]
				children = append(children, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return b.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						if b.Hovered() {
							pointer.CursorPointer.Add(gtx.Ops)
						}
						bg, border, fg, wt := color.NRGBA{}, color.NRGBA{}, p.TextSecondary, font.Medium
						borderDp := float32(0)
						if selected {
							bg = p.SurfaceRaised
							border = p.BorderSubtle
							borderDp = 0.5
							fg = p.TextPrimary
							wt = font.SemiBold
						} else if b.Hovered() {
							fg = p.TextPrimary
						}
						return drawSurfaceBoxStroke(gtx, bg, border, borderDp, (heightDp-6)/2, func(gtx layout.Context) layout.Dimensions {
							gtx.Constraints.Min.Y = innerH
							return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Left: unit.Dp(11), Right: unit.Dp(11)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, lbl, 11.5, wt, fg)
								})
							})
						})
					})
				}))
			}
			return layout.Flex{Axis: layout.Horizontal, Alignment: layout.Middle}.Layout(gtx, children...)
		})
	})
}

// drawDeviceIconBox renders a 34x34dp device icon container matching Mac AISessionDeviceManagerView.
func drawDeviceIconBox(gtx layout.Context, p Palette, icon vecIcon, tint color.NRGBA) layout.Dimensions {
	if tint.A == 0 {
		tint = p.TextPrimary
	}
	px := gtx.Dp(34)
	sz := image.Pt(px, px)
	fillRoundedRect(gtx, sz, 8, p.FillSecondary)
	strokeRoundedRect(gtx, sz, 8, p.BorderSubtle, 0.5)
	gtx.Constraints.Min = sz
	gtx.Constraints.Max = sz
	return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		return drawVecIcon(gtx, icon, 14, tint)
	})
}

// drawWarningBanner renders a 10dp-radius amber warning callout with optional dismiss button.
func drawWarningBanner(gtx layout.Context, th *material.Theme, p Palette, title, detail string, closeBtn *widget.Clickable) layout.Dimensions {
	return drawSurfaceBoxStroke(gtx, p.StatusCheckFill, withAlpha(p.StatusCheckText, 0x45), 0.75, 10, func(gtx layout.Context) layout.Dimensions {
		return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(10), Top: unit.Dp(10), Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Alignment: layout.Start}.Layout(gtx,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Top: unit.Dp(1), Right: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return drawVecIcon(gtx, iconWarning, 15, p.StatusCheckText)
					})
				}),
				layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							if title == "" {
								return layout.Dimensions{}
							}
							return drawBodyLabel(gtx, th, title, 12.2, font.SemiBold, p.StatusCheckText, 1.3, 0)
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							if detail == "" {
								return layout.Dimensions{}
							}
							top := unit.Dp(0)
							if title != "" {
								top = unit.Dp(2)
							}
							return layout.Inset{Top: top}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawBodyLabel(gtx, th, detail, 11.4, font.Normal, p.TextSecondary, 1.35, 0)
							})
						}),
					)
				}),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					if closeBtn == nil {
						return layout.Dimensions{}
					}
					return layout.Inset{Left: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return closeBtn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							if closeBtn.Hovered() {
								pointer.CursorPointer.Add(gtx.Ops)
							}
							bg := color.NRGBA{}
							if closeBtn.Hovered() {
								bg = withAlpha(p.StatusCheckText, 0x24)
							}
							return drawSurfaceBoxStroke(gtx, bg, color.NRGBA{}, 0, 6, func(gtx layout.Context) layout.Dimensions {
								return layout.UniformInset(unit.Dp(4)).Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawVecIcon(gtx, iconClose, 11, p.StatusCheckText)
								})
							})
						})
					})
				}),
			)
		})
	})
}

// drawRadioDot renders a 16dp circular radio indicator without colliding with views_pages.go's drawRadioIndicator.
func drawRadioDot(gtx layout.Context, p Palette, selected bool) layout.Dimensions {
	d := gtx.Dp(16)
	sz := image.Pt(d, d)
	if selected {
		return layout.Stack{Alignment: layout.Center}.Layout(gtx,
			layout.Stacked(func(gtx layout.Context) layout.Dimensions {
				fillRoundedRect(gtx, sz, 8, p.ActionPrimary)
				return layout.Dimensions{Size: sz}
			}),
			layout.Stacked(func(gtx layout.Context) layout.Dimensions {
				return drawDot(gtx, 6, p.OnActionPrimary)
			}),
		)
	}
	fillRoundedRect(gtx, sz, 8, p.SurfaceCard)
	strokeRoundedRect(gtx, sz, 8, p.BorderStrong, 1.0)
	return layout.Dimensions{Size: sz}
}

// drawRadioCard renders a 10dp-radius selectable role card matching Mac roleRadioCard.
func drawRadioCard(gtx layout.Context, th *material.Theme, p Palette, btn *widget.Clickable, selected bool, title, subtitle string) layout.Dimensions {
	return btn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		if btn.Hovered() {
			pointer.CursorPointer.Add(gtx.Ops)
		}
		bg := p.SurfaceBase
		border := p.BorderSubtle
		borderDp := float32(0.75)
		if selected {
			bg = p.FillSecondary
			border = p.ActionPrimary
			borderDp = 1.0
		} else if btn.Hovered() {
			bg = p.SurfaceCardHover
			border = p.BorderStrong
		}
		return drawSurfaceBoxStroke(gtx, bg, border, borderDp, 10, func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: unit.Dp(13), Right: unit.Dp(13), Top: unit.Dp(11), Bottom: unit.Dp(11)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Start}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Top: unit.Dp(1), Right: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return drawRadioDot(gtx, p, selected)
						})
					}),
					layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, title, 12.8, font.SemiBold, p.TextPrimary)
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								if subtitle == "" {
									return layout.Dimensions{}
								}
								return layout.Inset{Top: unit.Dp(3)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawBodyLabel(gtx, th, subtitle, 11.2, font.Normal, p.TextSecondary, 1.32, 0)
								})
							}),
						)
					}),
				)
			})
		})
	})
}

// drawToolChip renders a tool source toggle chip matching Mac AISessionInWindowSettingsView.toolChip.
func drawToolChip(gtx layout.Context, th *material.Theme, p Palette, btn *widget.Clickable, name string, detected bool, count int, checked bool) layout.Dimensions {
	return btn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		if btn.Hovered() {
			pointer.CursorPointer.Add(gtx.Ops)
		}
		bg := p.SurfaceBase
		border := p.BorderSubtle
		if checked {
			bg = p.FillSecondary
			border = p.BorderStrong
		} else if btn.Hovered() {
			bg = p.SurfaceCardHover
			border = p.BorderStrong
		}
		return drawSurfaceBoxStroke(gtx, bg, border, 0.75, 8, func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: unit.Dp(10), Right: unit.Dp(10), Top: unit.Dp(8), Bottom: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Right: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							boxSz := gtx.Dp(15)
							sz := image.Pt(boxSz, boxSz)
							if checked {
								return layout.Stack{Alignment: layout.Center}.Layout(gtx,
									layout.Stacked(func(gtx layout.Context) layout.Dimensions {
										fillRoundedRect(gtx, sz, 4, p.ActionPrimary)
										return layout.Dimensions{Size: sz}
									}),
									layout.Stacked(func(gtx layout.Context) layout.Dimensions {
										return drawVecIcon(gtx, iconCheck, 9.5, p.OnActionPrimary)
									}),
								)
							}
							fillRoundedRect(gtx, sz, 4, p.SurfaceCard)
							strokeRoundedRect(gtx, sz, 4, p.BorderStrong, 1.0)
							return layout.Dimensions{Size: sz}
						})
					}),
					layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
						return drawSingleLineLabel(gtx, th, name, 12.2, font.Medium, p.TextPrimary)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						if !detected && count <= 0 {
							return layout.Dimensions{}
						}
						return layout.Inset{Left: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									if !detected {
										return layout.Dimensions{}
									}
									return drawBadgePill(gtx, th, p, "已检测", p.StatusSafeFill, p.StatusSafeText)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									if count <= 0 {
										return layout.Dimensions{}
									}
									left := unit.Dp(0)
									if detected {
										left = unit.Dp(5)
									}
									return layout.Inset{Left: left}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return drawSingleLineMono(gtx, th, formatIntCompact(count), 10.5, font.Medium, p.TextTertiary)
									})
								}),
							)
						})
					}),
				)
			})
		})
	})
}

func formatIntCompact(n int) string {
	if n == 0 {
		return "0"
	}
	neg := n < 0
	if neg {
		n = -n
	}
	var buf [20]byte
	i := len(buf)
	for n > 0 {
		i--
		buf[i] = byte('0' + n%10)
		n /= 10
	}
	if neg {
		i--
		buf[i] = '-'
	}
	return string(buf[i:])
}

// drawDropdownTrigger renders a compact FillSecondary 6dp-radius dropdown trigger button.
func drawDropdownTrigger(gtx layout.Context, th *material.Theme, p Palette, btn *widget.Clickable, leadingIcon vecIcon, label string) layout.Dimensions {
	gtx.Constraints.Min = image.Point{}
	hPx := gtx.Dp(28)
	return btn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		if btn.Hovered() {
			pointer.CursorPointer.Add(gtx.Ops)
		}
		bg := p.FillSecondary
		border := p.BorderSubtle
		if btn.Pressed() {
			bg = p.FillSecondaryPressed
			border = p.BorderStrong
		} else if btn.Hovered() {
			bg = p.FillSecondaryHov
			border = p.BorderStrong
		}
		return drawSurfaceBoxStroke(gtx, bg, border, 0.5, 6, func(gtx layout.Context) layout.Dimensions {
			gtx.Constraints.Min.Y = hPx
			return layout.Inset{Left: unit.Dp(9), Right: unit.Dp(7)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						if leadingIcon == iconNone {
							return layout.Dimensions{}
						}
						return layout.Inset{Right: unit.Dp(5)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return drawVecIcon(gtx, leadingIcon, 12.5, p.TextSecondary)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawSingleLineLabel(gtx, th, label, 11.8, font.Medium, p.TextPrimary)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(5)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return drawVecIcon(gtx, iconChevronDown, 11, p.TextTertiary)
						})
					}),
				)
			})
		})
	})
}

// drawDropdownPopup renders a floating SurfaceRaised dropdown menu with active checkmark.
func drawDropdownPopup(gtx layout.Context, th *material.Theme, p Palette, items []string, selectedIdx int, itemBtns []*widget.Clickable) layout.Dimensions {
	gtx.Constraints.Min = image.Point{}
	minW := gtx.Dp(160)
	return drawSurfaceBoxStroke(gtx, p.SurfaceRaised, p.BorderStrong, 1.0, 10, func(gtx layout.Context) layout.Dimensions {
		return layout.UniformInset(unit.Dp(5)).Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			rows := make([]layout.FlexChild, 0, len(items))
			for i, item := range items {
				if i >= len(itemBtns) {
					break
				}
				i, item := i, item
				b := itemBtns[i]
				selected := i == selectedIdx
				rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return b.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						if b.Hovered() {
							pointer.CursorPointer.Add(gtx.Ops)
						}
						bg := color.NRGBA{}
						fg := p.TextPrimary
						wt := font.Normal
						if b.Hovered() {
							bg = p.FillSecondary
						}
						if selected {
							wt = font.SemiBold
						}
						gtx.Constraints.Min.X = minW
						hPx := gtx.Dp(28)
						return drawSurfaceBoxStroke(gtx, bg, color.NRGBA{}, 0, 6, func(gtx layout.Context) layout.Dimensions {
							gtx.Constraints.Min.Y = hPx
							return layout.Inset{Left: unit.Dp(8), Right: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										checkSlot := gtx.Dp(16)
										return layout.Inset{Right: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											gtx.Constraints.Min = image.Pt(checkSlot, checkSlot)
											gtx.Constraints.Max = image.Pt(checkSlot, checkSlot)
											if !selected {
												return layout.Dimensions{Size: image.Pt(checkSlot, checkSlot)}
											}
											return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
												return drawVecIcon(gtx, iconCheck, 11.5, p.TextPrimary)
											})
										})
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawSingleLineLabel(gtx, th, item, 12, wt, fg)
									}),
								)
							})
						})
					})
				}))
			}
			return layout.Flex{Axis: layout.Vertical}.Layout(gtx, rows...)
		})
	})
}

// drawPortInput renders a 90x30dp right-aligned monospace numeric input box.
func drawPortInput(gtx layout.Context, th *material.Theme, p Palette, ed *widget.Editor, placeholder string) layout.Dimensions {
	ed.SingleLine = true
	ed.Submit = true
	ed.Alignment = text.End
	wPx := gtx.Dp(90)
	hPx := gtx.Dp(30)
	focused := gtx.Focused(ed)
	gtx.Constraints.Min = image.Pt(wPx, hPx)
	gtx.Constraints.Max = image.Pt(wPx, hPx)
	return layout.Background{}.Layout(gtx,
		func(gtx layout.Context) layout.Dimensions {
			sz := image.Pt(wPx, hPx)
			fillRoundedRect(gtx, sz, 8, p.SurfaceBase)
			border := p.BorderStrong
			widthDp := float32(1.0)
			if focused {
				border = p.ActionPrimary
				widthDp = 1.5
			}
			strokeRoundedRect(gtx, sz, 8, border, widthDp)
			return layout.Dimensions{Size: sz}
		},
		func(gtx layout.Context) layout.Dimensions {
			gtx.Constraints.Min = image.Pt(wPx, hPx)
			gtx.Constraints.Max = image.Pt(wPx, hPx)
			return layout.E.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				gtx.Constraints.Min.Y = 0
				return layout.Inset{Left: unit.Dp(10), Right: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					gtx.Constraints.Min.X = gtx.Constraints.Max.X
					e := material.Editor(th, ed, placeholder)
					e.Font.Typeface = monoTypeface
					e.Color = p.TextPrimary
					e.HintColor = p.TextTertiary
					e.SelectionColor = p.SelectionColor
					e.TextSize = 12
					e.LineHeightScale = 1.0
					return e.Layout(gtx)
				})
			})
		},
	)
}
