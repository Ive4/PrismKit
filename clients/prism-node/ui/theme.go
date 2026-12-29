// SPDX-License-Identifier: MIT
package main

import (
	"image"
	"image/color"
	"os/exec"
	"runtime"
	"strings"

	"gioui.org/font"
	"gioui.org/layout"
	"gioui.org/op/clip"
	"gioui.org/op/paint"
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

func detectSystemDarkMode() bool {
	switch runtime.GOOS {
	case "darwin":
		out, err := exec.Command("defaults", "read", "-g", "AppleInterfaceStyle").Output()
		return err == nil && strings.Contains(strings.ToLower(string(out)), "dark")
	case "windows":
		out, err := exec.Command("reg", "query",
			`HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize`,
			"/v", "AppsUseLightTheme").Output()
		if err != nil {
			return false
		}
		return strings.Contains(string(out), "0x0")
	default:
		out, err := exec.Command("gsettings", "get", "org.gnome.desktop.interface", "color-scheme").Output()
		return err == nil && strings.Contains(strings.ToLower(string(out)), "dark")
	}
}

type buttonRole int

const (
	rolePrimary buttonRole = iota
	roleSecondary
	roleSoft
	roleQuiet
	roleDestructive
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

func strokeRoundedRect(gtx layout.Context, size image.Point, radiusDp unit.Dp, strokeColor color.NRGBA, width float32) {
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
	paint.FillShape(gtx.Ops, strokeColor, clip.Stroke{Path: rr.Path(gtx.Ops), Width: width}.Op())
}

func drawCard(gtx layout.Context, p Palette, radiusDp unit.Dp, content layout.Widget) layout.Dimensions {
	return layout.Background{}.Layout(gtx,
		func(gtx layout.Context) layout.Dimensions {
			sz := gtx.Constraints.Min
			fillRoundedRect(gtx, sz, radiusDp, p.SurfaceCard)
			strokeRoundedRect(gtx, sz, radiusDp, p.BorderSubtle, 1)
			return layout.Dimensions{Size: sz}
		},
		content,
	)
}

func drawSurfaceBox(gtx layout.Context, bg, border color.NRGBA, radiusDp unit.Dp, content layout.Widget) layout.Dimensions {
	return layout.Background{}.Layout(gtx,
		func(gtx layout.Context) layout.Dimensions {
			sz := gtx.Constraints.Min
			if bg.A > 0 {
				fillRoundedRect(gtx, sz, radiusDp, bg)
			}
			if border.A > 0 {
				strokeRoundedRect(gtx, sz, radiusDp, border, 1)
			}
			return layout.Dimensions{Size: sz}
		},
		content,
	)
}

func drawDivider(gtx layout.Context, p Palette) layout.Dimensions {
	sz := image.Pt(gtx.Constraints.Max.X, 1)
	fillRoundedRect(gtx, sz, 0, p.BorderSubtle)
	return layout.Dimensions{Size: sz}
}

func drawDot(gtx layout.Context, diameterDp unit.Dp, col color.NRGBA) layout.Dimensions {
	d := gtx.Dp(diameterDp)
	sz := image.Pt(d, d)
	fillRoundedRect(gtx, sz, diameterDp/2, col)
	return layout.Dimensions{Size: sz}
}

func drawBrandBadge(gtx layout.Context, p Palette, sizeDp unit.Dp) layout.Dimensions {
	px := gtx.Dp(sizeDp)
	sz := image.Pt(px, px)
	fillRoundedRect(gtx, sz, 8, p.ActionPrimary)
	iconDp := sizeDp * 0.62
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
		if fw < h {
			fw = h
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
	lbl.Font.Weight = weight
	return lbl.Layout(gtx)
}

func drawMonoLabel(gtx layout.Context, th *material.Theme, text string, size unit.Sp, weight font.Weight, col color.NRGBA) layout.Dimensions {
	lbl := material.Label(th, size, text)
	lbl.Color = col
	lbl.Font.Typeface = "Go Mono"
	lbl.Font.Weight = weight
	return lbl.Layout(gtx)
}

func drawBodyLabel(gtx layout.Context, th *material.Theme, text string, size unit.Sp, weight font.Weight, col color.NRGBA, lineHeightScale float32, maxLines int) layout.Dimensions {
	lbl := material.Label(th, size, text)
	lbl.Color = col
	lbl.Font.Weight = weight
	if lineHeightScale > 0 {
		lbl.LineHeightScale = lineHeightScale
	}
	if maxLines > 0 {
		lbl.MaxLines = maxLines
	}
	return lbl.Layout(gtx)
}

func drawPillButton(gtx layout.Context, th *material.Theme, p Palette, btn *widget.Clickable, text string, role buttonRole, small bool) layout.Dimensions {
	return drawIconPillButton(gtx, th, p, btn, iconNone, text, role, small)
}

func drawIconPillButton(gtx layout.Context, th *material.Theme, p Palette, btn *widget.Clickable, icon vecIcon, text string, role buttonRole, small bool) layout.Dimensions {
	bg, fg, border := p.FillSecondary, p.TextPrimary, p.BorderStrong
	hasBorder := true
	switch role {
	case rolePrimary:
		bg, fg = p.ActionPrimary, p.OnActionPrimary
		hasBorder = false
	case roleSoft:
		bg, fg, border = p.FillSecondary, p.TextPrimary, p.BorderSubtle
	case roleQuiet:
		bg, fg = color.NRGBA{}, p.TextSecondary
		hasBorder = false
	case roleDestructive:
		bg, fg = p.ActionDestructive, rgb(0xFFFFFF)
		hasBorder = false
	}
	if btn.Pressed() {
		switch role {
		case rolePrimary:
			bg = p.ActionPrimaryPressed
		case roleSecondary, roleSoft, roleQuiet:
			bg = p.FillSecondaryPressed
		case roleDestructive:
			bg = p.ActionDestructiveHov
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
		}
	}
	padH := unit.Dp(14)
	padV := unit.Dp(7)
	fontSize := unit.Sp(12.5)
	iconSize := unit.Dp(14)
	if small {
		padH = unit.Dp(11)
		padV = unit.Dp(5)
		fontSize = unit.Sp(11.5)
		iconSize = unit.Dp(13)
	}
	return btn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		return layout.Background{}.Layout(gtx,
			func(gtx layout.Context) layout.Dimensions {
				sz := gtx.Constraints.Min
				if bg.A > 0 {
					fillRoundedRect(gtx, sz, 999, bg)
				}
				if hasBorder {
					strokeRoundedRect(gtx, sz, 999, border, 1)
				}
				return layout.Dimensions{Size: sz}
			},
			func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Left: padH, Right: padH, Top: padV, Bottom: padV}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					if icon == iconNone {
						return drawLabel(gtx, th, text, fontSize, font.SemiBold, fg)
					}
					return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Right: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawVecIcon(gtx, icon, iconSize, fg)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawLabel(gtx, th, text, fontSize, font.SemiBold, fg)
						}),
					)
				})
			},
		)
	})
}

func drawBadgePill(gtx layout.Context, th *material.Theme, text string, bg, fg color.NRGBA) layout.Dimensions {
	return drawBadgePillMono(gtx, th, text, bg, fg, false)
}

func drawBadgePillMono(gtx layout.Context, th *material.Theme, text string, bg, fg color.NRGBA, mono bool) layout.Dimensions {
	return drawSurfaceBox(gtx, bg, color.NRGBA{}, 6, func(gtx layout.Context) layout.Dimensions {
		return layout.Inset{Left: unit.Dp(8), Right: unit.Dp(8), Top: unit.Dp(3), Bottom: unit.Dp(3)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			if mono {
				return drawMonoLabel(gtx, th, text, 10.5, font.Bold, fg)
			}
			return drawLabel(gtx, th, text, 10.5, font.SemiBold, fg)
		})
	})
}

func drawSegmentedControl(gtx layout.Context, th *material.Theme, p Palette, btns []*widget.Clickable, labels []string, activeIdx int) layout.Dimensions {
	return drawSurfaceBox(gtx, p.FillSecondary, p.BorderSubtle, 999, func(gtx layout.Context) layout.Dimensions {
		return layout.UniformInset(unit.Dp(3)).Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			children := make([]layout.FlexChild, 0, len(labels))
			for i, lbl := range labels {
				i, lbl := i, lbl
				selected := i == activeIdx
				b := btns[i]
				children = append(children, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return b.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						bg, border, fg, wt := color.NRGBA{}, color.NRGBA{}, p.TextSecondary, font.Medium
						if selected {
							bg = p.SurfaceRaised
							border = p.BorderSubtle
							fg = p.TextPrimary
							wt = font.SemiBold
						} else if b.Hovered() {
							fg = p.TextPrimary
						}
						return drawSurfaceBox(gtx, bg, border, 999, func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(12), Top: unit.Dp(4), Bottom: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawLabel(gtx, th, lbl, 11.5, wt, fg)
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
	if focused {
		border = p.ActionPrimary
	}
	return drawSurfaceBox(gtx, p.FillSecondary, border, 999, func(gtx layout.Context) layout.Dimensions {
		return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(8), Top: unit.Dp(7), Bottom: unit.Dp(7)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					col := p.TextTertiary
					if focused {
						col = p.TextPrimary
					}
					return layout.Inset{Right: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return drawVecIcon(gtx, iconSearch, 14, col)
					})
				}),
				layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
					e := material.Editor(th, ed, hint)
					e.Color = p.TextPrimary
					e.HintColor = p.TextTertiary
					e.TextSize = 12.5
					return e.Layout(gtx)
				}),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					if clearBtn == nil || ed.Text() == "" {
						return layout.Dimensions{}
					}
					return clearBtn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						bg := p.BorderSubtle
						if clearBtn.Hovered() {
							bg = p.BorderStrong
						}
						return drawSurfaceBox(gtx, bg, color.NRGBA{}, 999, func(gtx layout.Context) layout.Dimensions {
							return layout.UniformInset(unit.Dp(3)).Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawVecIcon(gtx, iconClose, 10, p.TextSecondary)
							})
						})
					})
				}),
			)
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
		return drawSurfaceBox(gtx, bg, border, 10, func(gtx layout.Context) layout.Dimensions {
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
										return drawVecIcon(gtx, iconCheck, 11, p.OnActionPrimary)
									}),
								)
							}
							fillRoundedRect(gtx, sz, 4, p.SurfaceCard)
							strokeRoundedRect(gtx, sz, 4, p.BorderStrong, 1.2)
							return layout.Dimensions{Size: sz}
						})
					}),
					layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
						return drawBodyLabel(gtx, th, label, 12, font.Medium, nameCol, 1.2, 1)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						if countText == "" {
							return layout.Dimensions{}
						}
						return drawMonoLabel(gtx, th, countText, 10.5, font.Normal, p.TextTertiary)
					}),
				)
			})
		})
	})
}

func drawSwitch(gtx layout.Context, p Palette, btn *widget.Clickable, on bool) layout.Dimensions {
	w := gtx.Dp(40)
	h := gtx.Dp(22)
	knob := gtx.Dp(18)
	trackCol := p.BorderStrong
	borderCol := p.BorderStrong
	if on {
		trackCol = p.StatusSafeText
		borderCol = color.NRGBA{}
	}
	if btn.Hovered() && !on {
		trackCol = p.TextTertiary
	}
	return btn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		sz := image.Pt(w, h)
		fillRoundedRect(gtx, sz, 11, trackCol)
		if borderCol.A > 0 {
			strokeRoundedRect(gtx, sz, 11, borderCol, 1)
		}
		pad := (h - knob) / 2
		knobX := pad
		if on {
			knobX = w - knob - pad
		}
		rect := image.Rect(knobX, pad, knobX+knob, pad+knob)
		rr := clip.UniformRRect(rect, knob/2)
		paint.FillShape(gtx.Ops, rgb(0xFFFFFF), rr.Op(gtx.Ops))
		if !p.IsDark {
			paint.FillShape(gtx.Ops, rgba(0x000000, 0x1A), clip.Stroke{Path: rr.Path(gtx.Ops), Width: 1}.Op())
		}
		return layout.Dimensions{Size: sz}
	})
}

func drawTextInput(gtx layout.Context, th *material.Theme, p Palette, ed *widget.Editor, hint string) layout.Dimensions {
	ed.SingleLine = true
	focused := gtx.Focused(ed)
	return layout.Background{}.Layout(gtx,
		func(gtx layout.Context) layout.Dimensions {
			sz := gtx.Constraints.Min
			fillRoundedRect(gtx, sz, 8, p.SurfaceBase)
			border := p.BorderStrong
			width := float32(1)
			if focused {
				border = p.ActionPrimary
				width = 1.5
			}
			strokeRoundedRect(gtx, sz, 8, border, width)
			return layout.Dimensions{Size: sz}
		},
		func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: unit.Dp(10), Right: unit.Dp(10), Top: unit.Dp(7), Bottom: unit.Dp(7)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				e := material.Editor(th, ed, hint)
				e.Color = p.TextPrimary
				e.HintColor = p.TextTertiary
				e.TextSize = 12
				return e.Layout(gtx)
			})
		},
	)
}
