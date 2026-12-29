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

// buildPrismIconImage renders a crisp Warm Graphite prism/hexagon icon.
func buildPrismIconImage(size int) *image.NRGBA {
	img := image.NewNRGBA(image.Rect(0, 0, size, size))
	bg := color.NRGBA{R: 0x35, G: 0x34, B: 0x31, A: 0xFF}
	fg := color.NRGBA{R: 0xEC, G: 0xEA, B: 0xE6, A: 0xFF}

	cx := float64(size) / 2.0
	cy := float64(size) / 2.0
	radius := float64(size) * 0.44
	cornerR := float64(size) * 0.22

	// Rounded square background
	for y := 0; y < size; y++ {
		for x := 0; x < size; x++ {
			px := math.Abs(float64(x)+0.5-cx) - (radius - cornerR)
			py := math.Abs(float64(y)+0.5-cy) - (radius - cornerR)
			dist := math.Hypot(math.Max(px, 0), math.Max(py, 0)) + math.Min(math.Max(px, py), 0) - cornerR
			if dist <= 0.5 {
				alpha := math.Max(0, math.Min(1, 0.5-dist))
				img.SetNRGBA(x, y, color.NRGBA{R: bg.R, G: bg.G, B: bg.B, A: uint8(alpha * 255)})
			}
		}
	}

	// Draw hexagon outline + center Y lines
	hr := float64(size) * 0.29
	pts := make([][2]float64, 6)
	for i := 0; i < 6; i++ {
		ang := -math.Pi/2 + float64(i)*math.Pi/3
		pts[i] = [2]float64{cx + hr*math.Cos(ang), cy + hr*math.Sin(ang)}
	}
	stroke := math.Max(1.3, float64(size)*0.068)
	drawSeg := func(ax, ay, bx, by float64) {
		dx, dy := bx-ax, by-ay
		l2 := dx*dx + dy*dy
		if l2 == 0 {
			return
		}
		for y := 0; y < size; y++ {
			for x := 0; x < size; x++ {
				px, py := float64(x)+0.5, float64(y)+0.5
				t := math.Max(0, math.Min(1, ((px-ax)*dx+(py-ay)*dy)/l2))
				d := math.Hypot(px-(ax+t*dx), py-(ay+t*dy))
				if d <= stroke*0.65+0.5 {
					cov := math.Max(0, math.Min(1, stroke*0.65+0.5-d))
					cur := img.NRGBAAt(x, y)
					r := uint8(float64(cur.R)*(1-cov) + float64(fg.R)*cov)
					g := uint8(float64(cur.G)*(1-cov) + float64(fg.G)*cov)
					b := uint8(float64(cur.B)*(1-cov) + float64(fg.B)*cov)
					img.SetNRGBA(x, y, color.NRGBA{R: r, G: g, B: b, A: 0xFF})
				}
			}
		}
	}
	for i := 0; i < 6; i++ {
		a, b := pts[i], pts[(i+1)%6]
		drawSeg(a[0], a[1], b[0], b[1])
	}
	drawSeg(cx, cy, pts[1][0], pts[1][1])
	drawSeg(cx, cy, pts[3][0], pts[3][1])
	drawSeg(cx, cy, pts[5][0], pts[5][1])
	return img
}

// buildIconPNG encodes the tray/window icon as PNG bytes.
func buildIconPNG(size int) []byte {
	var buf bytes.Buffer
	_ = png.Encode(&buf, buildPrismIconImage(size))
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
	_ = binary.Write(&buf, binary.LittleEndian, uint16(1))                  // color planes
	_ = binary.Write(&buf, binary.LittleEndian, uint16(32))                 // bpp
	_ = binary.Write(&buf, binary.LittleEndian, uint32(len(pngBytes)))      // image size
	_ = binary.Write(&buf, binary.LittleEndian, uint32(6+16))               // data offset
	buf.Write(pngBytes)
	return buf.Bytes()
}

func platformTrayIcon() []byte {
	return buildIconPNG(32)
}
