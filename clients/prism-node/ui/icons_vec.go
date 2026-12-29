// SPDX-License-Identifier: MIT
package main

import (
	"image"
	"image/color"
	"math"

	"gioui.org/f32"
	"gioui.org/layout"
	"gioui.org/op/clip"
	"gioui.org/op/paint"
	"gioui.org/unit"
)

type vecIcon int

const (
	iconNone vecIcon = iota
	iconPrism
	iconOverview
	iconSessions
	iconMasters
	iconSettings
	iconSearch
	iconRefresh
	iconCopy
	iconKey
	iconFolder
	iconCheck
	iconClose
	iconShield
)

func strokePath(gtx layout.Context, col color.NRGBA, strokeWidthDp float32, build func(p *clip.Path)) {
	var path clip.Path
	path.Begin(gtx.Ops)
	build(&path)
	w := float32(gtx.Dp(unit.Dp(strokeWidthDp)))
	if w < 1 {
		w = 1
	}
	paint.FillShape(gtx.Ops, col, clip.Stroke{Path: path.End(), Width: w}.Op())
}

func pathRoundedBox(p *clip.Path, x, y, w, h, r float32, s func(float32, float32) f32.Point) {
	if r > w/2 {
		r = w / 2
	}
	if r > h/2 {
		r = h / 2
	}
	const k = 0.55228475
	p.MoveTo(s(x+r, y))
	p.LineTo(s(x+w-r, y))
	p.CubeTo(s(x+w-r+r*k, y), s(x+w, y+r-r*k), s(x+w, y+r))
	p.LineTo(s(x+w, y+h-r))
	p.CubeTo(s(x+w, y+h-r+r*k), s(x+w-r+r*k, y+h), s(x+w-r, y+h))
	p.LineTo(s(x+r, y+h))
	p.CubeTo(s(x+r-r*k, y+h), s(x, y+h-r+r*k), s(x, y+h-r))
	p.LineTo(s(x, y+r))
	p.CubeTo(s(x, y+r-r*k), s(x+r-r*k, y), s(x+r, y))
	p.Close()
}

func pathCircle(p *clip.Path, cx, cy, r float32, s func(float32, float32) f32.Point) {
	const k = 0.55228475
	p.MoveTo(s(cx+r, cy))
	p.CubeTo(s(cx+r, cy+r*k), s(cx+r*k, cy+r), s(cx, cy+r))
	p.CubeTo(s(cx-r*k, cy+r), s(cx-r, cy+r*k), s(cx-r, cy))
	p.CubeTo(s(cx-r, cy-r*k), s(cx-r*k, cy-r), s(cx, cy-r))
	p.CubeTo(s(cx+r*k, cy-r), s(cx+r, cy-r*k), s(cx+r, cy))
	p.Close()
}

func pathArc(p *clip.Path, cx, cy, r, startDeg, endDeg float32, steps int, s func(float32, float32) f32.Point) {
	for i := 0; i <= steps; i++ {
		t := float64(i) / float64(steps)
		ang := (float64(startDeg) + t*float64(endDeg-startDeg)) * math.Pi / 180
		pt := s(cx+r*float32(math.Cos(ang)), cy+r*float32(math.Sin(ang)))
		if i == 0 {
			p.MoveTo(pt)
		} else {
			p.LineTo(pt)
		}
	}
}

// drawVecIcon draws a crisp monochrome stroke icon scaled from a 24x24 viewBox.
func drawVecIcon(gtx layout.Context, icon vecIcon, sizeDp unit.Dp, col color.NRGBA) layout.Dimensions {
	if icon == iconNone {
		return layout.Dimensions{}
	}
	px := gtx.Dp(sizeDp)
	scale := float32(px) / 24.0
	s := func(x, y float32) f32.Point {
		return f32.Pt(x*scale, y*scale)
	}
	strokeW := float32(1.5)
	if sizeDp <= 13 {
		strokeW = 1.65
	}
	if icon == iconPrism {
		strokeW = 1.85
	}
	if icon == iconCheck {
		strokeW = 2.0
	}

	strokePath(gtx, col, strokeW, func(p *clip.Path) {
		switch icon {
		case iconPrism:
			p.MoveTo(s(12, 3))
			p.LineTo(s(20, 7.5))
			p.LineTo(s(20, 16.5))
			p.LineTo(s(12, 21))
			p.LineTo(s(4, 16.5))
			p.LineTo(s(4, 7.5))
			p.Close()
			p.MoveTo(s(12, 12))
			p.LineTo(s(20, 7.5))
			p.MoveTo(s(12, 12))
			p.LineTo(s(12, 21))
			p.MoveTo(s(12, 12))
			p.LineTo(s(4, 7.5))

		case iconOverview:
			pathRoundedBox(p, 3.5, 3.5, 7, 7, 1.8, s)
			pathRoundedBox(p, 13.5, 3.5, 7, 7, 1.8, s)
			pathRoundedBox(p, 3.5, 13.5, 7, 7, 1.8, s)
			pathRoundedBox(p, 13.5, 13.5, 7, 7, 1.8, s)

		case iconSessions:
			pathRoundedBox(p, 4, 4, 16, 16, 2.5, s)
			p.MoveTo(s(8, 9))
			p.LineTo(s(16, 9))
			p.MoveTo(s(8, 12.5))
			p.LineTo(s(16, 12.5))
			p.MoveTo(s(8, 16))
			p.LineTo(s(12.5, 16))

		case iconMasters, iconShield:
			p.MoveTo(s(12, 3))
			p.LineTo(s(19.5, 6.2))
			p.LineTo(s(19.5, 11.8))
			p.CubeTo(s(19.5, 16.2), s(16.4, 19.6), s(12, 21))
			p.CubeTo(s(7.6, 19.6), s(4.5, 16.2), s(4.5, 11.8))
			p.LineTo(s(4.5, 6.2))
			p.Close()
			p.MoveTo(s(8.8, 12.1))
			p.LineTo(s(11, 14.3))
			p.LineTo(s(15.4, 9.8))

		case iconSettings:
			// Three clean horizontal sliders
			p.MoveTo(s(4, 7))
			p.LineTo(s(8, 7))
			p.MoveTo(s(13, 7))
			p.LineTo(s(20, 7))
			pathCircle(p, 10.5, 7, 2.1, s)

			p.MoveTo(s(4, 12))
			p.LineTo(s(12.5, 12))
			p.MoveTo(s(17.5, 12))
			p.LineTo(s(20, 12))
			pathCircle(p, 15, 12, 2.1, s)

			p.MoveTo(s(4, 17))
			p.LineTo(s(7, 17))
			p.MoveTo(s(12, 17))
			p.LineTo(s(20, 17))
			pathCircle(p, 9.5, 17, 2.1, s)

		case iconSearch:
			pathCircle(p, 10.8, 10.8, 6.2, s)
			p.MoveTo(s(15.4, 15.4))
			p.LineTo(s(20, 20))

		case iconRefresh:
			pathArc(p, 12, 12, 7.2, -38, 142, 14, s)
			p.MoveTo(s(18.8, 4.2))
			p.LineTo(s(17.8, 8.2))
			p.LineTo(s(14.1, 7.3))
			pathArc(p, 12, 12, 7.2, 142, 322, 14, s)
			p.MoveTo(s(5.2, 19.8))
			p.LineTo(s(6.2, 15.8))
			p.LineTo(s(9.9, 16.7))

		case iconCopy:
			pathRoundedBox(p, 9, 9, 11, 11, 2.2, s)
			p.MoveTo(s(6.5, 15))
			p.LineTo(s(5.8, 15))
			p.CubeTo(s(4.8, 15), s(4, 14.2), s(4, 13.2))
			p.LineTo(s(4, 5.8))
			p.CubeTo(s(4, 4.8), s(4.8, 4), s(5.8, 4))
			p.LineTo(s(13.2, 4))
			p.CubeTo(s(14.2, 4), s(15, 4.8), s(15, 5.8))
			p.LineTo(s(15, 6.5))

		case iconKey:
			pathCircle(p, 8.5, 12, 4.2, s)
			p.MoveTo(s(12.7, 12))
			p.LineTo(s(20.5, 12))
			p.MoveTo(s(17.5, 12))
			p.LineTo(s(17.5, 15.5))
			p.MoveTo(s(20.5, 12))
			p.LineTo(s(20.5, 15))

		case iconFolder:
			p.MoveTo(s(3.5, 7.2))
			p.CubeTo(s(3.5, 6.0), s(4.4, 5.2), s(5.6, 5.2))
			p.LineTo(s(9.5, 5.2))
			p.LineTo(s(11.6, 7.8))
			p.LineTo(s(18.4, 7.8))
			p.CubeTo(s(19.6, 7.8), s(20.5, 8.7), s(20.5, 9.9))
			p.LineTo(s(20.5, 17.0))
			p.CubeTo(s(20.5, 18.2), s(19.6, 19.0), s(18.4, 19.0))
			p.LineTo(s(5.6, 19.0))
			p.CubeTo(s(4.4, 19.0), s(3.5, 18.2), s(3.5, 17.0))
			p.Close()

		case iconCheck:
			p.MoveTo(s(5, 12.6))
			p.LineTo(s(9.8, 17.4))
			p.LineTo(s(19.2, 7.2))

		case iconClose:
			p.MoveTo(s(6.5, 6.5))
			p.LineTo(s(17.5, 17.5))
			p.MoveTo(s(17.5, 6.5))
			p.LineTo(s(6.5, 17.5))
		}
	})

	return layout.Dimensions{Size: image.Pt(px, px)}
}
