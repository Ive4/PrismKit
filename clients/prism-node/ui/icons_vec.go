// SPDX-License-Identifier: MIT
package main

import (
	"image"
	"image/color"
	"math"
	"strings"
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
	iconLaptop
	iconPC
	iconServer
	iconLayers
	iconChevronLeft
	iconTrash
	iconNoSign
	iconNetwork
	iconWarning
	iconSwap
	iconCode
	iconCpu
	iconWind
	iconBolt
	iconGrid
	iconPlane
	iconChat
	iconWand
	iconCursor
	iconInbox
	iconBook
	iconPlug
	iconClock
	iconDoc
	iconArchive
	iconCalendar
	iconPulse
	iconAlert
	iconInfo
	iconCheckCircle
	iconXCircle
	iconPlay
	iconStop
	iconExternal
	iconEye
	iconFilter
	iconMore
	iconPlus
	iconLock
	iconWifi
	iconEdit
	iconRelay
	iconBot
	iconNote
	iconGear
	iconArrowRight
	iconHome
	iconSun
	iconMoon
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
		// 棱心聚光（Prism Core）24x24 线性几何，对齐 Resources/AIHubIcon-Mono.svg
		// 外圆角正六边形（尖角在上下，圆弧半径 ~2.1）
		p.MoveTo(s(10.6, 3.2))
		p.QuadTo(s(12, 2.39), s(13.4, 3.2))
		p.LineTo(s(18.7, 6.26))
		p.QuadTo(s(20.1, 7.07), s(20.1, 8.68))
		p.LineTo(s(20.1, 15.32))
		p.QuadTo(s(20.1, 16.93), s(18.7, 17.74))
		p.LineTo(s(13.4, 20.8))
		p.QuadTo(s(12, 21.61), s(10.6, 20.8))
		p.LineTo(s(5.3, 17.74))
		p.QuadTo(s(3.9, 16.93), s(3.9, 15.32))
		p.LineTo(s(3.9, 8.68))
		p.QuadTo(s(3.9, 7.07), s(5.3, 6.26))
		p.Close()
		// 内正三角形
		p.MoveTo(s(12, 7.8))
		p.LineTo(s(15.64, 14.1))
		p.LineTo(s(8.36, 14.1))
		p.Close()
		// 三条切向折射射线
		p.MoveTo(s(12, 7.8))
		p.LineTo(s(14.34, 3.75))
		p.MoveTo(s(15.64, 14.1))
		p.LineTo(s(17.97, 18.15))
		p.MoveTo(s(8.36, 14.1))
		p.LineTo(s(3.9, 14.1))
		// 中心棱核圆点
		pathCircle(p, 12, 12, 0.35, s)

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

	case iconLaptop:
		pathRoundedBox(p, 4.5, 5.5, 15, 10.5, 1.8, s)
		p.MoveTo(s(2.5, 18.5))
		p.LineTo(s(21.5, 18.5))
		p.MoveTo(s(9.5, 16))
		p.LineTo(s(14.5, 16))

	case iconPC:
		// Monitor + side tower
		pathRoundedBox(p, 3, 5.5, 12.5, 10, 1.6, s)
		p.MoveTo(s(9.2, 15.5))
		p.LineTo(s(9.2, 18.5))
		p.MoveTo(s(6.2, 18.5))
		p.LineTo(s(12.2, 18.5))
		pathRoundedBox(p, 17, 5, 4.2, 13.5, 1.1, s)
		p.MoveTo(s(19.1, 8.2))
		p.LineTo(s(19.1, 9.2))
		p.MoveTo(s(19.1, 15.2))
		p.LineTo(s(19.1, 15.6))

	case iconServer:
		// Dual rack server unit
		pathRoundedBox(p, 3.5, 4.5, 17, 6.2, 1.6, s)
		pathRoundedBox(p, 3.5, 13.3, 17, 6.2, 1.6, s)
		p.MoveTo(s(7, 7.6))
		p.LineTo(s(7.8, 7.6))
		p.MoveTo(s(7, 16.4))
		p.LineTo(s(7.8, 16.4))
		p.MoveTo(s(11, 7.6))
		p.LineTo(s(17, 7.6))
		p.MoveTo(s(11, 16.4))
		p.LineTo(s(17, 16.4))

	case iconLayers:
		// Stacked 3D layers
		p.MoveTo(s(12, 4))
		p.LineTo(s(20.5, 8.3))
		p.LineTo(s(12, 12.6))
		p.LineTo(s(3.5, 8.3))
		p.Close()
		p.MoveTo(s(3.5, 12.5))
		p.LineTo(s(12, 16.8))
		p.LineTo(s(20.5, 12.5))
		p.MoveTo(s(3.5, 16.3))
		p.LineTo(s(12, 20.6))
		p.LineTo(s(20.5, 16.3))

	case iconChevronLeft:
		p.MoveTo(s(14.8, 6.5))
		p.LineTo(s(8.8, 12))
		p.LineTo(s(14.8, 17.5))

	case iconTrash:
		p.MoveTo(s(4.5, 7))
		p.LineTo(s(19.5, 7))
		p.MoveTo(s(9.2, 7))
		p.LineTo(s(9.2, 4.8))
		p.CubeTo(s(9.2, 4.1), s(9.8, 3.6), s(10.5, 3.6))
		p.LineTo(s(13.5, 3.6))
		p.CubeTo(s(14.2, 3.6), s(14.8, 4.1), s(14.8, 4.8))
		p.LineTo(s(14.8, 7))
		p.MoveTo(s(6.5, 7))
		p.LineTo(s(7.4, 18.6))
		p.CubeTo(s(7.5, 19.6), s(8.3, 20.3), s(9.3, 20.3))
		p.LineTo(s(14.7, 20.3))
		p.CubeTo(s(15.7, 20.3), s(16.5, 19.6), s(16.6, 18.6))
		p.LineTo(s(17.5, 7))
		p.MoveTo(s(10.3, 11))
		p.LineTo(s(10.3, 16.2))
		p.MoveTo(s(13.7, 11))
		p.LineTo(s(13.7, 16.2))

	case iconNoSign:
		pathCircle(p, 12, 12, 8.2, s)
		p.MoveTo(s(6.3, 6.3))
		p.LineTo(s(17.7, 17.7))

	case iconNetwork:
		pathRoundedBox(p, 9.2, 3.5, 5.6, 4.8, 1.3, s)
		pathRoundedBox(p, 3.5, 15.7, 5.6, 4.8, 1.3, s)
		pathRoundedBox(p, 14.9, 15.7, 5.6, 4.8, 1.3, s)
		p.MoveTo(s(12, 8.3))
		p.LineTo(s(12, 12.2))
		p.MoveTo(s(6.3, 12.2))
		p.LineTo(s(17.7, 12.2))
		p.MoveTo(s(6.3, 12.2))
		p.LineTo(s(6.3, 15.7))
		p.MoveTo(s(17.7, 12.2))
		p.LineTo(s(17.7, 15.7))

	case iconWarning:
		p.MoveTo(s(12, 3.8))
		p.LineTo(s(20.6, 19.2))
		p.CubeTo(s(20.9, 19.8), s(20.5, 20.4), s(19.8, 20.4))
		p.LineTo(s(4.2, 20.4))
		p.CubeTo(s(3.5, 20.4), s(3.1, 19.8), s(3.4, 19.2))
		p.Close()
		p.MoveTo(s(12, 9.6))
		p.LineTo(s(12, 14.2))
		p.MoveTo(s(12, 16.9))
		p.LineTo(s(12, 17.3))

	case iconSwap:
		p.MoveTo(s(4.5, 8.5))
		p.LineTo(s(19.5, 8.5))
		p.MoveTo(s(15.8, 5))
		p.LineTo(s(19.5, 8.5))
		p.LineTo(s(15.8, 12))
		p.MoveTo(s(19.5, 15.5))
		p.LineTo(s(4.5, 15.5))
		p.MoveTo(s(8.2, 12))
		p.LineTo(s(4.5, 15.5))
		p.LineTo(s(8.2, 19))

	case iconCode:
		p.MoveTo(s(8.2, 7.5))
		p.LineTo(s(3.5, 12))
		p.LineTo(s(8.2, 16.5))
		p.MoveTo(s(15.8, 7.5))
		p.LineTo(s(20.5, 12))
		p.LineTo(s(15.8, 16.5))
		p.MoveTo(s(13.5, 5.5))
		p.LineTo(s(10.5, 18.5))

	case iconCpu:
		pathRoundedBox(p, 6.8, 6.8, 10.4, 10.4, 1.8, s)
		pathRoundedBox(p, 10, 10, 4, 4, 0.8, s)
		p.MoveTo(s(9.5, 3.8))
		p.LineTo(s(9.5, 6.8))
		p.MoveTo(s(14.5, 3.8))
		p.LineTo(s(14.5, 6.8))
		p.MoveTo(s(9.5, 17.2))
		p.LineTo(s(9.5, 20.2))
		p.MoveTo(s(14.5, 17.2))
		p.LineTo(s(14.5, 20.2))
		p.MoveTo(s(3.8, 9.5))
		p.LineTo(s(6.8, 9.5))
		p.MoveTo(s(3.8, 14.5))
		p.LineTo(s(6.8, 14.5))
		p.MoveTo(s(17.2, 9.5))
		p.LineTo(s(20.2, 9.5))
		p.MoveTo(s(17.2, 14.5))
		p.LineTo(s(20.2, 14.5))

	case iconWind:
		p.MoveTo(s(3.5, 9))
		p.LineTo(s(14.8, 9))
		p.CubeTo(s(16.8, 9), s(16.8, 5.5), s(14.6, 5.5))
		p.CubeTo(s(13.4, 5.5), s(12.6, 6.3), s(12.6, 7.2))
		p.MoveTo(s(3.5, 13))
		p.LineTo(s(17.8, 13))
		p.CubeTo(s(19.8, 13), s(19.8, 9.6), s(17.6, 9.6))
		p.MoveTo(s(3.5, 17))
		p.LineTo(s(12.2, 17))
		p.CubeTo(s(14.2, 17), s(14.2, 20), s(12.1, 20))

	case iconBolt:
		p.MoveTo(s(13.3, 3.2))
		p.LineTo(s(5.5, 13.2))
		p.LineTo(s(11.6, 13.2))
		p.LineTo(s(10.7, 20.8))
		p.LineTo(s(18.5, 10.8))
		p.LineTo(s(12.4, 10.8))
		p.Close()

	case iconGrid:
		pathCircle(p, 7.5, 7.5, 3.1, s)
		pathCircle(p, 16.5, 7.5, 3.1, s)
		pathCircle(p, 7.5, 16.5, 3.1, s)
		pathCircle(p, 16.5, 16.5, 3.1, s)

	case iconPlane:
		p.MoveTo(s(20.5, 4))
		p.LineTo(s(3.5, 11.2))
		p.LineTo(s(10.5, 13.5))
		p.LineTo(s(12.8, 20.5))
		p.Close()
		p.MoveTo(s(20.5, 4))
		p.LineTo(s(10.5, 13.5))

	case iconChat:
		p.MoveTo(s(5.5, 5))
		p.LineTo(s(18.5, 5))
		p.CubeTo(s(19.8, 5), s(20.5, 5.8), s(20.5, 7))
		p.LineTo(s(20.5, 14.5))
		p.CubeTo(s(20.5, 15.7), s(19.8, 16.5), s(18.5, 16.5))
		p.LineTo(s(9.5, 16.5))
		p.LineTo(s(4.8, 20))
		p.LineTo(s(5.4, 16.5))
		p.CubeTo(s(4.2, 16.3), s(3.5, 15.5), s(3.5, 14.5))
		p.LineTo(s(3.5, 7))
		p.CubeTo(s(3.5, 5.8), s(4.2, 5), s(5.5, 5))
		p.Close()
		p.MoveTo(s(8, 9.5))
		p.LineTo(s(16, 9.5))
		p.MoveTo(s(8, 12.6))
		p.LineTo(s(13.2, 12.6))

	case iconWand:
		p.MoveTo(s(4.5, 19.5))
		p.LineTo(s(15.5, 8.5))
		p.MoveTo(s(13.2, 6.2))
		p.LineTo(s(17.8, 10.8))
		// Small sparkles
		p.MoveTo(s(18.5, 3.8))
		p.LineTo(s(18.5, 6.8))
		p.MoveTo(s(17, 5.3))
		p.LineTo(s(20, 5.3))
		p.MoveTo(s(7.5, 4.5))
		p.LineTo(s(7.5, 7.5))
		p.MoveTo(s(6, 6))
		p.LineTo(s(9, 6))

	case iconCursor:
		p.MoveTo(s(6.5, 4))
		p.LineTo(s(18.2, 12.2))
		p.LineTo(s(12.6, 13.1))
		p.LineTo(s(10.2, 18.8))
		p.Close()
		p.MoveTo(s(12.8, 13.5))
		p.LineTo(s(16.8, 19.5))

	case iconInbox:
		p.MoveTo(s(4, 13.5))
		p.LineTo(s(6.2, 6.2))
		p.CubeTo(s(6.4, 5.5), s(7.0, 5), s(7.6, 5))
		p.LineTo(s(16.4, 5))
		p.CubeTo(s(17.0, 5), s(17.6, 5.5), s(17.8, 6.2))
		p.LineTo(s(20, 13.5))
		p.LineTo(s(20, 18))
		p.CubeTo(s(20, 18.6), s(19.6, 19), s(19, 19))
		p.LineTo(s(5, 19))
		p.CubeTo(s(4.4, 19), s(4, 18.6), s(4, 18))
		p.Close()
		p.MoveTo(s(4, 13.5))
		p.LineTo(s(8.5, 13.5))
		p.LineTo(s(9.5, 15.5))
		p.LineTo(s(14.5, 15.5))
		p.LineTo(s(15.5, 13.5))
		p.LineTo(s(20, 13.5))

	case iconBook:
		p.MoveTo(s(5, 4.5))
		p.LineTo(s(14.5, 4.5))
		p.CubeTo(s(15.9, 4.5), s(17, 5.6), s(17, 7))
		p.LineTo(s(17, 19.5))
		p.LineTo(s(7.5, 19.5))
		p.CubeTo(s(6.1, 19.5), s(5, 18.4), s(5, 17))
		p.Close()
		p.MoveTo(s(5, 17))
		p.CubeTo(s(5, 15.6), s(6.1, 14.5), s(7.5, 14.5))
		p.LineTo(s(17, 14.5))
		p.MoveTo(s(9, 8.5))
		p.LineTo(s(13.5, 8.5))

	case iconPlug:
		p.MoveTo(s(9, 3.5))
		p.LineTo(s(9, 7.5))
		p.MoveTo(s(15, 3.5))
		p.LineTo(s(15, 7.5))
		p.MoveTo(s(6.5, 7.5))
		p.LineTo(s(17.5, 7.5))
		p.LineTo(s(17.5, 11))
		p.CubeTo(s(17.5, 14.0), s(15.0, 16.5), s(12, 16.5))
		p.CubeTo(s(9.0, 16.5), s(6.5, 14.0), s(6.5, 11))
		p.Close()
		p.MoveTo(s(12, 16.5))
		p.LineTo(s(12, 20.5))

	case iconClock:
		pathCircle(p, 12, 12, 8.5, s)
		p.MoveTo(s(12, 7.5))
		p.LineTo(s(12, 12))
		p.LineTo(s(15, 14))

	case iconDoc, iconNote:
		p.MoveTo(s(6.5, 3.5))
		p.LineTo(s(14, 3.5))
		p.LineTo(s(18, 7.5))
		p.LineTo(s(18, 19))
		p.CubeTo(s(18, 19.8), s(17.3, 20.5), s(16.5, 20.5))
		p.LineTo(s(6.5, 20.5))
		p.CubeTo(s(5.7, 20.5), s(5, 19.8), s(5, 19))
		p.LineTo(s(5, 5))
		p.CubeTo(s(5, 4.2), s(5.7, 3.5), s(6.5, 3.5))
		p.Close()
		p.MoveTo(s(14, 3.5))
		p.LineTo(s(14, 8))
		p.LineTo(s(18, 8))
		if icon == iconNote {
			p.MoveTo(s(8.5, 12))
			p.LineTo(s(14.5, 12))
			p.MoveTo(s(8.5, 15.5))
			p.LineTo(s(12.5, 15.5))
		}

	case iconArchive:
		pathRoundedBox(p, 3.5, 4.5, 17, 4, 1, s)
		p.MoveTo(s(5, 8.5))
		p.LineTo(s(5, 18))
		p.CubeTo(s(5, 18.8), s(5.7, 19.5), s(6.5, 19.5))
		p.LineTo(s(17.5, 19.5))
		p.CubeTo(s(18.3, 19.5), s(19, 18.8), s(19, 18))
		p.LineTo(s(19, 8.5))
		p.MoveTo(s(10, 12.5))
		p.LineTo(s(14, 12.5))

	case iconCalendar:
		pathRoundedBox(p, 4, 5.5, 16, 14.5, 2, s)
		p.MoveTo(s(4, 10))
		p.LineTo(s(20, 10))
		p.MoveTo(s(8.5, 3.5))
		p.LineTo(s(8.5, 7.5))
		p.MoveTo(s(15.5, 3.5))
		p.LineTo(s(15.5, 7.5))

	case iconPulse:
		p.MoveTo(s(3, 12))
		p.LineTo(s(7, 12))
		p.LineTo(s(9, 7))
		p.LineTo(s(13, 17))
		p.LineTo(s(15, 12))
		p.LineTo(s(21, 12))

	case iconAlert:
		p.MoveTo(s(12, 4.2))
		p.LineTo(s(20.6, 19.5))
		p.LineTo(s(3.4, 19.5))
		p.Close()
		p.MoveTo(s(12, 10))
		p.LineTo(s(12, 14.2))
		p.MoveTo(s(12, 16.8))
		p.LineTo(s(12, 17.3))

	case iconInfo:
		pathCircle(p, 12, 12, 8.5, s)
		p.MoveTo(s(12, 11))
		p.LineTo(s(12, 16))
		p.MoveTo(s(12, 7.8))
		p.LineTo(s(12, 8.4))

	case iconCheckCircle:
		pathCircle(p, 12, 12, 8.5, s)
		p.MoveTo(s(8.3, 12.2))
		p.LineTo(s(10.8, 14.7))
		p.LineTo(s(15.7, 9.7))

	case iconXCircle:
		pathCircle(p, 12, 12, 8.5, s)
		p.MoveTo(s(9.2, 9.2))
		p.LineTo(s(14.8, 14.8))
		p.MoveTo(s(14.8, 9.2))
		p.LineTo(s(9.2, 14.8))

	case iconPlay:
		p.MoveTo(s(8, 5.5))
		p.LineTo(s(8, 18.5))
		p.LineTo(s(18.5, 12))
		p.Close()

	case iconStop:
		pathRoundedBox(p, 6.5, 6.5, 11, 11, 2, s)

	case iconExternal:
		p.MoveTo(s(14, 4))
		p.LineTo(s(20, 4))
		p.LineTo(s(20, 10))
		p.MoveTo(s(20, 4))
		p.LineTo(s(11, 13))
		p.MoveTo(s(18, 14))
		p.LineTo(s(18, 18.5))
		p.CubeTo(s(18, 19.3), s(17.3, 20), s(16.5, 20))
		p.LineTo(s(5.5, 20))
		p.CubeTo(s(4.7, 20), s(4, 19.3), s(4, 18.5))
		p.LineTo(s(4, 7.5))
		p.CubeTo(s(4, 6.7), s(4.7, 6), s(5.5, 6))
		p.LineTo(s(10, 6))

	case iconEye:
		p.MoveTo(s(2.5, 12))
		p.CubeTo(s(5.5, 6.2), s(8.7, 5.5), s(12, 5.5))
		p.CubeTo(s(15.3, 5.5), s(18.5, 6.2), s(21.5, 12))
		p.CubeTo(s(18.5, 17.8), s(15.3, 18.5), s(12, 18.5))
		p.CubeTo(s(8.7, 18.5), s(5.5, 17.8), s(2.5, 12))
		p.Close()
		pathCircle(p, 12, 12, 2.8, s)

	case iconFilter:
		p.MoveTo(s(4, 6))
		p.LineTo(s(20, 6))
		p.MoveTo(s(7, 12))
		p.LineTo(s(17, 12))
		p.MoveTo(s(10, 18))
		p.LineTo(s(14, 18))

	case iconMore:
		pathCircle(p, 6, 12, 1.1, s)
		pathCircle(p, 12, 12, 1.1, s)
		pathCircle(p, 18, 12, 1.1, s)

	case iconPlus:
		p.MoveTo(s(12, 5))
		p.LineTo(s(12, 19))
		p.MoveTo(s(5, 12))
		p.LineTo(s(19, 12))

	case iconLock:
		pathRoundedBox(p, 5, 10.5, 14, 9.5, 2, s)
		p.MoveTo(s(8.5, 10.5))
		p.LineTo(s(8.5, 8))
		p.CubeTo(s(8.5, 6.0), s(10.0, 4.5), s(12, 4.5))
		p.CubeTo(s(14.0, 4.5), s(15.5, 6.0), s(15.5, 8))
		p.LineTo(s(15.5, 10.5))

	case iconWifi:
		pathArc(p, 12, 19, 12.5, -135, -45, 14, s)
		pathArc(p, 12, 19, 8.5, -135, -45, 12, s)
		pathArc(p, 12, 19, 4.5, -135, -45, 10, s)
		pathCircle(p, 12, 19, 0.9, s)

	case iconEdit:
		p.MoveTo(s(15.5, 4.5))
		p.LineTo(s(19.5, 8.5))
		p.LineTo(s(9, 19))
		p.LineTo(s(5, 19))
		p.LineTo(s(5, 15))
		p.Close()
		p.MoveTo(s(13, 7))
		p.LineTo(s(17, 11))

	case iconRelay:
		p.MoveTo(s(4, 8))
		p.LineTo(s(15.5, 8))
		p.CubeTo(s(17.7, 8), s(19.5, 9.8), s(19.5, 12))
		p.CubeTo(s(19.5, 14.2), s(17.7, 16), s(15.5, 16))
		p.LineTo(s(8, 16))
		p.MoveTo(s(11, 12.5))
		p.LineTo(s(7.5, 16))
		p.LineTo(s(11, 19.5))

	case iconBot:
		pathRoundedBox(p, 5, 8, 14, 11, 3, s)
		p.MoveTo(s(12, 4.5))
		p.LineTo(s(12, 8))
		pathCircle(p, 9.5, 13.5, 0.9, s)
		pathCircle(p, 14.5, 13.5, 0.9, s)

	case iconGear:
		pathCircle(p, 12, 12, 3.0, s)
		pathCircle(p, 12, 12, 7.6, s)
		p.MoveTo(s(12, 2.6))
		p.LineTo(s(12, 4.8))
		p.MoveTo(s(12, 19.2))
		p.LineTo(s(12, 21.4))
		p.MoveTo(s(2.6, 12))
		p.LineTo(s(4.8, 12))
		p.MoveTo(s(19.2, 12))
		p.LineTo(s(21.4, 12))

	case iconArrowRight:
		p.MoveTo(s(5, 12))
		p.LineTo(s(19, 12))
		p.MoveTo(s(13, 6))
		p.LineTo(s(19, 12))
		p.LineTo(s(13, 18))

	case iconHome:
		p.MoveTo(s(4, 10.5))
		p.LineTo(s(12, 4))
		p.LineTo(s(20, 10.5))
		p.MoveTo(s(6, 9.5))
		p.LineTo(s(6, 19))
		p.LineTo(s(18, 19))
		p.LineTo(s(18, 9.5))

	case iconSun:
		pathCircle(p, 12, 12, 4, s)
		p.MoveTo(s(12, 2.5))
		p.LineTo(s(12, 4.5))
		p.MoveTo(s(12, 19.5))
		p.LineTo(s(12, 21.5))
		p.MoveTo(s(2.5, 12))
		p.LineTo(s(4.5, 12))
		p.MoveTo(s(19.5, 12))
		p.LineTo(s(21.5, 12))

	case iconMoon:
		pathArc(p, 12, 12, 7.8, -50, 210, 18, s)
	}
}

func platformVecIcon(platform string) vecIcon {
	switch strings.ToLower(strings.TrimSpace(platform)) {
	case "windows":
		return iconPC
	case "linux":
		return iconServer
	default:
		return iconLaptop
	}
}

func toolVecIcon(toolID string) vecIcon {
	switch strings.ToLower(strings.TrimSpace(toolID)) {
	case "antigravity":
		return iconSparkles
	case "claude":
		return iconTerminal
	case "codex":
		return iconCode
	case "t3code":
		return iconLayers
	case "alma":
		return iconOverview
	case "gemini":
		return iconWand
	case "opencode":
		return iconCpu
	case "cursor":
		return iconCursor
	case "windsurf":
		return iconWind
	case "pi":
		return iconGrid
	case "amp":
		return iconBolt
	case "hermes":
		return iconPlane
	case "aider":
		return iconChat
	case "custom":
		return iconFolder
	default:
		return iconSessions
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
