// SPDX-License-Identifier: MIT
package main

import (
	"image"
	"image/color"
	"math"
	"sync"

	"gioui.org/f32"
	"gioui.org/layout"
	"gioui.org/op"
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
	iconBranch
	iconChevronRight
	iconChevronDown
	iconWrench
	iconUser
	iconSparkles
	iconDevices
	iconRadar
	iconTerminal
	iconLink
	iconDownload
)

type iconCacheKey struct {
	icon vecIcon
	px   int
}

type cachedIconPath struct {
	ops  op.Ops
	spec clip.PathSpec
}

var (
	iconCacheMu sync.Mutex
	iconCache   = make(map[iconCacheKey]*cachedIconPath)
)

func getCachedIconPath(icon vecIcon, px int) clip.PathSpec {
	key := iconCacheKey{icon: icon, px: px}
	iconCacheMu.Lock()
	if entry, ok := iconCache[key]; ok {
		spec := entry.spec
		iconCacheMu.Unlock()
		return spec
	}
	if len(iconCache) > 256 {
		clear(iconCache)
	}
	entry := &cachedIconPath{}
	scale := float32(px) / 24.0
	s := func(x, y float32) f32.Point {
		return f32.Pt(x*scale, y*scale)
	}
	var path clip.Path
	path.Begin(&entry.ops)
	buildVecIconPath(&path, icon, s)
	entry.spec = path.End()
	iconCache[key] = entry
	iconCacheMu.Unlock()
	return entry.spec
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

func buildVecIconPath(p *clip.Path, icon vecIcon, s func(float32, float32) f32.Point) {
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
		// Crisp single open arc with clean top-right arrowhead (matches Mac / prototype icon).
		pathArc(p, 12, 12, 7.2, -30, 285, 22, s)
		p.MoveTo(s(13.8, 4.2))
		p.LineTo(s(18.5, 5.2))
		p.LineTo(s(17.5, 9.8))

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

	case iconBranch:
		pathCircle(p, 7, 6.5, 2.2, s)
		pathCircle(p, 7, 17.5, 2.2, s)
		pathCircle(p, 17, 9, 2.2, s)
		p.MoveTo(s(7, 8.7))
		p.LineTo(s(7, 15.3))
		p.MoveTo(s(17, 11.2))
		p.CubeTo(s(17, 14.2), s(11, 14.2), s(7, 15.3))

	case iconChevronRight:
		p.MoveTo(s(9.2, 6.5))
		p.LineTo(s(15.2, 12))
		p.LineTo(s(9.2, 17.5))

	case iconChevronDown:
		p.MoveTo(s(6.5, 9.2))
		p.LineTo(s(12, 15.2))
		p.LineTo(s(17.5, 9.2))

	case iconWrench:
		p.MoveTo(s(14.7, 6.3))
		p.CubeTo(s(13.8, 8.5), s(14.6, 10.7), s(16.6, 11.5))
		p.LineTo(s(19.6, 8.5))
		p.CubeTo(s(20.1, 10.7), s(19.4, 13.0), s(17.6, 14.5))
		p.CubeTo(s(15.8, 16.0), s(13.4, 16.3), s(11.4, 15.3))
		p.LineTo(s(6.6, 20.1))
		p.CubeTo(s(5.8, 20.9), s(4.5, 20.9), s(3.8, 20.1))
		p.CubeTo(s(3.0, 19.3), s(3.0, 18.0), s(3.8, 17.2))
		p.LineTo(s(8.6, 12.4))
		p.CubeTo(s(7.7, 10.4), s(8.0, 8.0), s(9.5, 6.2))
		p.CubeTo(s(11.0, 4.4), s(13.4, 3.8), s(15.5, 4.4))
		p.LineTo(s(14.7, 6.3))
		p.Close()

	case iconUser:
		pathCircle(p, 12, 8.2, 3.7, s)
		p.MoveTo(s(5.0, 19.6))
		p.CubeTo(s(5.5, 15.8), s(8.3, 14.0), s(12, 14.0))
		p.CubeTo(s(15.7, 14.0), s(18.5, 15.8), s(19.0, 19.6))

	case iconSparkles:
		// Four-point star sparkle
		p.MoveTo(s(12, 3.5))
		p.CubeTo(s(12.6, 8.8), s(15.2, 11.4), s(20.5, 12))
		p.CubeTo(s(15.2, 12.6), s(12.6, 15.2), s(12, 20.5))
		p.CubeTo(s(11.4, 15.2), s(8.8, 12.6), s(3.5, 12))
		p.CubeTo(s(8.8, 11.4), s(11.4, 8.8), s(12, 3.5))
		p.Close()

	case iconDevices:
		// Desktop monitor + base stand
		pathRoundedBox(p, 3.5, 4.5, 17, 11.5, 2.0, s)
		p.MoveTo(s(9.5, 16))
		p.LineTo(s(9.5, 19.5))
		p.MoveTo(s(14.5, 16))
		p.LineTo(s(14.5, 19.5))
		p.MoveTo(s(7.5, 19.5))
		p.LineTo(s(16.5, 19.5))

	case iconRadar:
		// Concentric discovery arcs + center node
		pathCircle(p, 12, 12, 2.1, s)
		pathArc(p, 12, 12, 5.6, -45, 45, 10, s)
		pathArc(p, 12, 12, 5.6, 135, 225, 10, s)
		pathArc(p, 12, 12, 9.0, -50, 50, 12, s)
		pathArc(p, 12, 12, 9.0, 130, 230, 12, s)

	case iconTerminal:
		pathRoundedBox(p, 3.5, 4.5, 17, 15, 2.4, s)
		p.MoveTo(s(7.5, 9.5))
		p.LineTo(s(10.8, 12))
		p.LineTo(s(7.5, 14.5))
		p.MoveTo(s(12.8, 14.5))
		p.LineTo(s(16.5, 14.5))

	case iconLink:
		p.MoveTo(s(10.2, 13.8))
		p.LineTo(s(13.8, 10.2))
		p.MoveTo(s(12.8, 7.6))
		p.LineTo(s(14.7, 5.7))
		p.CubeTo(s(16.2, 4.2), s(18.6, 4.2), s(20.0, 5.7))
		p.CubeTo(s(21.4, 7.1), s(21.4, 9.5), s(20.0, 11.0))
		p.LineTo(s(18.1, 12.9))
		p.MoveTo(s(11.2, 16.4))
		p.LineTo(s(9.3, 18.3))
		p.CubeTo(s(7.8, 19.8), s(5.4, 19.8), s(4.0, 18.3))
		p.CubeTo(s(2.6, 16.9), s(2.6, 14.5), s(4.0, 13.0))
		p.LineTo(s(5.9, 11.1))

	case iconDownload:
		p.MoveTo(s(12, 4.5))
		p.LineTo(s(12, 15.2))
		p.MoveTo(s(8.0, 11.5))
		p.LineTo(s(12, 15.5))
		p.LineTo(s(16.0, 11.5))
		p.MoveTo(s(4.5, 16.5))
		p.LineTo(s(4.5, 18.5))
		p.CubeTo(s(4.5, 19.3), s(5.2, 20.0), s(6.0, 20.0))
		p.LineTo(s(18.0, 20.0))
		p.CubeTo(s(18.8, 20.0), s(19.5, 19.3), s(19.5, 18.5))
		p.LineTo(s(19.5, 16.5))
	}
}

// drawVecIcon draws a crisp monochrome stroke icon scaled from a 24x24 viewBox,
// backed by a persistent clip.PathSpec cache so Gio's GPU path cache hits every frame.
func drawVecIcon(gtx layout.Context, icon vecIcon, sizeDp unit.Dp, col color.NRGBA) layout.Dimensions {
	if icon == iconNone {
		return layout.Dimensions{}
	}
	px := gtx.Dp(sizeDp)
	if px <= 0 {
		return layout.Dimensions{}
	}
	strokeDp := float32(1.35)
	if sizeDp >= 18 {
		strokeDp = 1.5
	}
	if icon == iconPrism || icon == iconCheck {
		strokeDp = 1.75
	}
	w := strokeDp * gtx.Metric.PxPerDp
	if w < 1.0 {
		w = 1.0
	}
	spec := getCachedIconPath(icon, px)
	paint.FillShape(gtx.Ops, col, clip.Stroke{Path: spec, Width: w}.Op())
	return layout.Dimensions{Size: image.Pt(px, px)}
}
