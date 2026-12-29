// SPDX-License-Identifier: MIT
package main

import (
	"bytes"
	"encoding/binary"
	"image"
	"image/color"
	"image/png"
	"math"
)

type rgbF struct{ r, g, b float64 }

type gradStop struct {
	t float64
	c rgbF
}

func lerpRGB(a, b rgbF, t float64) rgbF {
	return rgbF{
		r: a.r + (b.r-a.r)*t,
		g: a.g + (b.g-a.g)*t,
		b: a.b + (b.b-a.b)*t,
	}
}

func sampleLinearGrad(x, y, x1, y1, x2, y2 float64, stops []gradStop) rgbF {
	dx, dy := x2-x1, y2-y1
	l2 := dx*dx + dy*dy
	t := 0.0
	if l2 > 0 {
		t = ((x-x1)*dx + (y-y1)*dy) / l2
	}
	if t <= stops[0].t {
		return stops[0].c
	}
	for i := 1; i < len(stops); i++ {
		if t <= stops[i].t {
			span := stops[i].t - stops[i-1].t
			u := 0.0
			if span > 0 {
				u = (t - stops[i-1].t) / span
			}
			return lerpRGB(stops[i-1].c, stops[i].c, u)
		}
	}
	return stops[len(stops)-1].c
}

func clamp01(v float64) float64 {
	if v < 0 {
		return 0
	}
	if v > 1 {
		return 1
	}
	return v
}

func sdfRoundRect(x, y, cx, cy, hw, hh, r float64) float64 {
	px := math.Abs(x-cx) - (hw - r)
	py := math.Abs(y-cy) - (hh - r)
	return math.Hypot(math.Max(px, 0), math.Max(py, 0)) + math.Min(math.Max(px, py), 0) - r
}

// sdfPointyHex returns signed distance to a pointy-top regular hexagon centered at (cx, cy)
// with inner apothem (center-to-vertical-side distance) r and corner radius cr.
func sdfPointyHex(x, y, cx, cy, apothem, cr float64) float64 {
	r := apothem - cr
	// Swap axes so Inigo Quilez flat-top hex SDF becomes pointy-top.
	qx := math.Abs(y - cy)
	qy := math.Abs(x - cx)
	const (
		kx = -0.8660254037844386
		ky = 0.5
		kz = 0.5773502691896258
	)
	dot := kx*qx + ky*qy
	if dot < 0 {
		qx -= 2 * dot * kx
		qy -= 2 * dot * ky
	}
	bound := kz * r
	if qx < -bound {
		qx = -bound
	} else if qx > bound {
		qx = bound
	}
	qy -= r
	d := math.Hypot(qx, qy)
	if qy < 0 {
		d = -d
	}
	return d - cr
}

// sdfEquilateralTri returns signed distance to an upright equilateral triangle centered at (cx, cy)
// with circumradius R and corner rounding cr.
func sdfEquilateralTri(x, y, cx, cy, R, cr float64) float64 {
	// Upright triangle (apex up): flip y so standard apex-up SDF applies cleanly.
	r := (R - cr*2) * 0.8660254037844386 // side half-length adjusted for rounding
	if r < 1 {
		r = 1
	}
	const k = 1.7320508075688772
	px := math.Abs(x - cx)
	py := -(y - cy) - r/k
	if px+k*py > 0 {
		px, py = (px-k*py)/2, (-k*px-py)/2
	}
	cl := -2 * r
	if px < cl {
		px = cl
	} else if px > 0 {
		px = 0
	}
	px -= -r
	d := math.Hypot(px, py)
	if py < 0 {
		d = -d
	}
	return -d - cr
}

func pointInPoly(x, y float64, poly [][2]float64) bool {
	inside := false
	n := len(poly)
	for i, j := 0, n-1; i < n; j, i = i, i+1 {
		xi, yi := poly[i][0], poly[i][1]
		xj, yj := poly[j][0], poly[j][1]
		if ((yi > y) != (yj > y)) && (x < (xj-xi)*(y-yi)/(yj-yi+1e-12)+xi) {
			inside = !inside
		}
	}
	return inside
}

func distToSeg(px, py, ax, ay, bx, by float64) float64 {
	dx, dy := bx-ax, by-ay
	l2 := dx*dx + dy*dy
	if l2 == 0 {
		return math.Hypot(px-ax, py-ay)
	}
	t := clamp01(((px-ax)*dx + (py-ay)*dy) / l2)
	return math.Hypot(px-(ax+t*dx), py-(ay+t*dy))
}

var (
	colorPlateRimStops = []gradStop{
		{0.00, rgbF{0xDE, 0xE5, 0xF3}},
		{0.31, rgbF{0xF1, 0xF4, 0xFF}},
		{0.84, rgbF{0xD4, 0xD9, 0xE7}},
		{1.00, rgbF{0xB6, 0xBD, 0xD3}},
	}
	colorPorcelainStops = []gradStop{
		{0.00, rgbF{0xFF, 0xFF, 0xFF}},
		{0.44, rgbF{0xF8, 0xFA, 0xFF}},
		{1.00, rgbF{0xE5, 0xE9, 0xF6}},
	}
	colorBladeSessionStops = []gradStop{
		{0.00, rgbF{0x00, 0xF2, 0xF5}},
		{0.36, rgbF{0x00, 0xC4, 0xFF}},
		{1.00, rgbF{0x00, 0x64, 0xFF}},
	}
	colorBladeDeviceStops = []gradStop{
		{0.00, rgbF{0x18, 0x64, 0xFF}},
		{0.48, rgbF{0x21, 0x21, 0xF2}},
		{1.00, rgbF{0x14, 0x08, 0xB8}},
	}
	colorBladeMemoryStops = []gradStop{
		{0.00, rgbF{0x8B, 0x2C, 0xFF}},
		{0.52, rgbF{0x5A, 0x0E, 0xE0}},
		{1.00, rgbF{0x25, 0x06, 0x8C}},
	}
	colorCoreStops = []gradStop{
		{0.00, rgbF{0x00, 0xC4, 0xFF}},
		{1.00, rgbF{0x5A, 0x0E, 0xE0}},
	}
	bladeMemoryPoly = [][2]float64{
		{512, 512}, {612.5, 570}, {813.5, 918}, {100, 918}, {100, 530}, {430, 530},
	}
	bladeSessionPoly = [][2]float64{
		{512, 396}, {713, 48}, {100, 48}, {100, 570}, {411.5, 570}, {512, 512},
	}
	innerCutoutTri = [][2]float64{
		{512, 396}, {411.5, 570}, {612.5, 570},
	}
)

// buildPrismColorIconImage renders the full-color porcelain "Prism Core" (棱心聚光)
// icon matching Resources/AIHubIcon-48.svg using 4x4 supersampling.
func buildPrismColorIconImage(size int) *image.NRGBA {
	if size <= 0 {
		size = 32
	}
	img := image.NewNRGBA(image.Rect(0, 0, size, size))
	const ss = 4
	scale := 1024.0 / float64(size)

	for y := 0; y < size; y++ {
		for x := 0; x < size; x++ {
			var accR, accG, accB, accA float64
			for sy := 0; sy < ss; sy++ {
				uy := (float64(y) + (float64(sy)+0.5)/ss) * scale
				for sx := 0; sx < ss; sx++ {
					ux := (float64(x) + (float64(sx)+0.5)/ss) * scale
					if sdfRoundRect(ux, uy, 512, 512, 448, 448, 213.333) > 0 {
						continue
					}
					c := sampleLinearGrad(ux, uy, 64+0.4*896, 64, 64+0.6*896, 960, colorPlateRimStops)
					if sdfRoundRect(ux, uy, 512, 512, 439.4667, 439.4667, 204.8) <= 0 {
						c = sampleLinearGrad(ux, uy, 72.5333+0.45*878.933, 72.5333, 72.5333+0.55*878.933, 951.4667, colorPorcelainStops)
						mx := (ux + 51.2) / 1.1
						my := (uy + 51.2) / 1.1
						if sdfPointyHex(mx, my, 512, 512, 259.8, 36) <= 0 && !pointInPoly(mx, my, innerCutoutTri) {
							bc := sampleLinearGrad(mx, my, 650, 240, 720, 740, colorBladeDeviceStops)
							if pointInPoly(mx, my, bladeMemoryPoly) {
								bc = sampleLinearGrad(mx, my, 740, 620, 290, 710, colorBladeMemoryStops)
							}
							if pointInPoly(mx, my, bladeSessionPoly) {
								bc = sampleLinearGrad(mx, my, 252, 260, 540, 520, colorBladeSessionStops)
							}
							c = bc
						} else if sdfEquilateralTri(mx, my, 512, 512, 44, 7.5) <= 0 {
							c = sampleLinearGrad(mx, my, 512, 466, 512, 536, colorCoreStops)
						}
					}
					accR += c.r
					accG += c.g
					accB += c.b
					accA += 1.0
				}
			}
			if accA > 0 {
				inv := 1.0 / accA
				a := accA / float64(ss*ss)
				img.SetNRGBA(x, y, color.NRGBA{
					R: uint8(math.Round(accR * inv)),
					G: uint8(math.Round(accG * inv)),
					B: uint8(math.Round(accB * inv)),
					A: uint8(math.Round(a * 255)),
				})
			}
		}
	}
	return img
}

// buildPrismTrayIconImage renders a high-contrast Warm Graphite monochrome "Prism Core"
// tray icon so it reads clearly on both light and dark Windows/Linux taskbars.
func buildPrismTrayIconImage(size int) *image.NRGBA {
	if size <= 0 {
		size = 32
	}
	img := image.NewNRGBA(image.Rect(0, 0, size, size))
	bg := rgbF{0x2B, 0x2A, 0x28}
	border := rgbF{0x4A, 0x48, 0x44}
	fg := rgbF{0xF2, 0xF0, 0xEC}

	const ss = 4
	scale := 24.0 / float64(size)
	halfStroke := 0.85

	lines := [][4]float64{
		// Inner equilateral triangle
		{12, 7.8, 15.64, 14.1},
		{15.64, 14.1, 8.36, 14.1},
		{8.36, 14.1, 12, 7.8},
		// 3 tangential aperture rays meeting the outer hex
		{12, 7.8, 14.34, 3.75},
		{15.64, 14.1, 17.97, 18.15},
		{8.36, 14.1, 3.9, 14.1},
	}

	for y := 0; y < size; y++ {
		for x := 0; x < size; x++ {
			var accR, accG, accB, accA float64
			for sy := 0; sy < ss; sy++ {
				uy := (float64(y) + (float64(sy)+0.5)/ss) * scale
				for sx := 0; sx < ss; sx++ {
					ux := (float64(x) + (float64(sx)+0.5)/ss) * scale
					bd := sdfRoundRect(ux, uy, 12, 12, 11.2, 11.2, 5.2)
					if bd > 0 {
						continue
					}
					c := bg
					if bd >= -0.95 {
						c = border
					}
					// Outer rounded hexagon outline (matching AIHubIcon-Mono.svg)
					hd := math.Abs(sdfPointyHex(ux, uy, 12, 12, 8.1, 2.1))
					onFg := hd <= halfStroke
					if !onFg {
						for _, seg := range lines {
							if distToSeg(ux, uy, seg[0], seg[1], seg[2], seg[3]) <= halfStroke {
								onFg = true
								break
							}
						}
					}
					if !onFg && math.Hypot(ux-12, uy-12) <= 0.85 {
						onFg = true
					}
					if onFg {
						c = fg
					}
					accR += c.r
					accG += c.g
					accB += c.b
					accA += 1.0
				}
			}
			if accA > 0 {
				inv := 1.0 / accA
				a := accA / float64(ss*ss)
				img.SetNRGBA(x, y, color.NRGBA{
					R: uint8(math.Round(accR * inv)),
					G: uint8(math.Round(accG * inv)),
					B: uint8(math.Round(accB * inv)),
					A: uint8(math.Round(a * 255)),
				})
			}
		}
	}
	return img
}

// buildPrismIconImage renders the full-color "Prism Core" icon for window icons.
func buildPrismIconImage(size int) *image.NRGBA {
	return buildPrismColorIconImage(size)
}

// buildIconPNG encodes the window icon as PNG bytes.
func buildIconPNG(size int) []byte {
	var buf bytes.Buffer
	_ = png.Encode(&buf, buildPrismColorIconImage(size))
	return buf.Bytes()
}

// buildIconICO wraps a PNG icon inside a valid single-entry Windows .ico file.
func buildIconICO(size int) []byte {
	pngBytes := buildIconPNG(size)
	var buf bytes.Buffer
	// ICONDIR header (6 bytes)
	_ = binary.Write(&buf, binary.LittleEndian, uint16(0)) // reserved
	_ = binary.Write(&buf, binary.LittleEndian, uint16(1)) // type: icon
	_ = binary.Write(&buf, binary.LittleEndian, uint16(1)) // count: 1
	// ICONDIRENTRY (16 bytes)
	dim := byte(size)
	if size >= 256 {
		dim = 0
	}
	buf.Write([]byte{dim, dim, 0, 0})
	_ = binary.Write(&buf, binary.LittleEndian, uint16(1))             // color planes
	_ = binary.Write(&buf, binary.LittleEndian, uint16(32))            // bpp
	_ = binary.Write(&buf, binary.LittleEndian, uint32(len(pngBytes))) // image size
	_ = binary.Write(&buf, binary.LittleEndian, uint32(6+16))          // data offset
	buf.Write(pngBytes)
	return buf.Bytes()
}

func platformTrayIcon() []byte {
	var buf bytes.Buffer
	_ = png.Encode(&buf, buildPrismTrayIconImage(32))
	return buf.Bytes()
}
