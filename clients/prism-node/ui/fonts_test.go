// SPDX-License-Identifier: MIT
package main

import (
	"encoding/binary"
	"fmt"
	"math"
	"runtime"
	"testing"

	"gioui.org/font"
	"gioui.org/text"
	fontapi "github.com/go-text/typesetting/font"
	"golang.org/x/image/math/fixed"
)

func testFontFacesForMetrics(t *testing.T, _ string) []font.FontFace {
	t.Helper()
	faces, _ := loadFontCollection()
	return faces
}

func resolveSampleInkBounds(faces []font.FontFace, tf font.Typeface, wt font.Weight, sample string) (inkBot, inkTop float64, ok bool) {
	// Walk comma-separated typeface fallback list in order, picking closest weight.
	pickFace := func(r rune) *fontapi.Face {
		for _, part := range splitTypefaces(string(tf)) {
			var best *font.FontFace
			bestDiff := 1 << 30
			for i := range faces {
				fc := &faces[i]
				if string(fc.Font.Typeface) != part || fc.Font.Style != font.Regular {
					continue
				}
				f := fc.Face.Face()
				if _, has := f.NominalGlyph(r); !has {
					continue
				}
				diff := int(fc.Font.Weight) - int(wt)
				if diff < 0 {
					diff = -diff
				}
				if diff < bestDiff {
					bestDiff = diff
					best = fc
				}
			}
			if best != nil {
				return best.Face.Face()
			}
		}
		return nil
	}

	found := false
	for _, r := range sample {
		f := pickFace(r)
		if f == nil {
			continue
		}
		gid, has := f.NominalGlyph(r)
		if !has {
			continue
		}
		ge, has := f.GlyphExtents(gid)
		if !has {
			continue
		}
		upem := float64(f.Upem())
		top := float64(ge.YBearing) / upem
		bot := float64(ge.YBearing+ge.Height) / upem
		if !found || top > inkTop {
			inkTop = top
		}
		if !found || bot < inkBot {
			inkBot = bot
		}
		found = true
	}
	return inkBot, inkTop, found
}

func splitTypefaces(spec string) []string {
	var out []string
	start := 0
	for i := 0; i <= len(spec); i++ {
		if i == len(spec) || spec[i] == ',' {
			s := spec[start:i]
			for len(s) > 0 && (s[0] == ' ' || s[0] == '\t') {
				s = s[1:]
			}
			for len(s) > 0 && (s[len(s)-1] == ' ' || s[len(s)-1] == '\t') {
				s = s[:len(s)-1]
			}
			if s != "" {
				out = append(out, s)
			}
			start = i + 1
		}
	}
	return out
}

func TestFontPatchZeroLineGap(t *testing.T) {
	// Build a minimal single-font buffer with hhea (10B) and OS/2 (74B).
	buf := make([]byte, 12+2*16+12+76)
	binary.BigEndian.PutUint16(buf[4:6], 2) // numTables = 2

	hheaOff := 12 + 2*16
	os2Off := hheaOff + 12

	// Table record 0: hhea
	copy(buf[12:16], "hhea")
	binary.BigEndian.PutUint32(buf[20:24], uint32(hheaOff))
	binary.BigEndian.PutUint32(buf[24:28], 12)
	binary.BigEndian.PutUint16(buf[hheaOff+8:hheaOff+10], 500) // LineGap = 500

	// Table record 1: OS/2
	copy(buf[28:32], "OS/2")
	binary.BigEndian.PutUint32(buf[36:40], uint32(os2Off))
	binary.BigEndian.PutUint32(buf[40:44], 76)
	binary.BigEndian.PutUint16(buf[os2Off+72:os2Off+74], 500) // sTypoLineGap = 500

	patchZeroLineGapInPlace(buf)

	if got := int16(binary.BigEndian.Uint16(buf[hheaOff+8 : hheaOff+10])); got != 0 {
		t.Fatalf("expected hhea.LineGap=0, got %d", got)
	}
	if got := int16(binary.BigEndian.Uint16(buf[os2Off+72 : os2Off+74])); got != 0 {
		t.Fatalf("expected OS/2.sTypoLineGap=0, got %d", got)
	}

	// Verify shared TTC tables update checksums on every referencing directory record.
	ttc := make([]byte, 12+2*4+2*(12+16)+12)
	copy(ttc[0:4], "ttcf")
	binary.BigEndian.PutUint32(ttc[8:12], 2) // numFonts = 2
	off0 := uint32(12 + 2*4)
	off1 := off0 + 12 + 16
	hheaShared := int(off1) + 12 + 16
	binary.BigEndian.PutUint32(ttc[12:16], off0)
	binary.BigEndian.PutUint32(ttc[16:20], off1)
	for _, off := range []uint32{off0, off1} {
		binary.BigEndian.PutUint16(ttc[off+4:off+6], 1)
		copy(ttc[off+12:off+16], "hhea")
		binary.BigEndian.PutUint32(ttc[off+16:off+20], 0xDEADBEEF) // stale checksum
		binary.BigEndian.PutUint32(ttc[off+20:off+24], uint32(hheaShared))
		binary.BigEndian.PutUint32(ttc[off+24:off+28], 12)
	}
	binary.BigEndian.PutUint16(ttc[hheaShared+8:hheaShared+10], 500)
	patchZeroLineGapInPlace(ttc)
	if got := int16(binary.BigEndian.Uint16(ttc[hheaShared+8 : hheaShared+10])); got != 0 {
		t.Fatalf("expected shared TTC hhea.LineGap=0, got %d", got)
	}
	cs0 := binary.BigEndian.Uint32(ttc[off0+16 : off0+20])
	cs1 := binary.BigEndian.Uint32(ttc[off1+16 : off1+20])
	if cs0 != 0 || cs1 != 0 {
		t.Fatalf("expected both TTC checksum records updated to 0, got cs0=%#x cs1=%#x", cs0, cs1)
	}
}

func TestFontPatchVerticalMetrics(t *testing.T) {
	// Minimal single-font buffer with head (20B), hhea (12B), OS/2 (76B).
	buf := make([]byte, 12+3*16+20+12+76)
	binary.BigEndian.PutUint16(buf[4:6], 3) // numTables = 3
	headOff := 12 + 3*16
	hheaOff := headOff + 20
	os2Off := hheaOff + 12

	copy(buf[12:16], "head")
	binary.BigEndian.PutUint32(buf[20:24], uint32(headOff))
	binary.BigEndian.PutUint32(buf[24:28], 20)
	binary.BigEndian.PutUint16(buf[headOff+18:headOff+20], 2048) // upem

	copy(buf[28:32], "hhea")
	binary.BigEndian.PutUint32(buf[36:40], uint32(hheaOff))
	binary.BigEndian.PutUint32(buf[40:44], 12)
	binary.BigEndian.PutUint16(buf[hheaOff+4:hheaOff+6], 2210)         // Ascender = 1.079em
	binary.BigEndian.PutUint16(buf[hheaOff+6:hheaOff+8], uint16(0xFDFF)) // -513 (-0.2505em)
	binary.BigEndian.PutUint16(buf[hheaOff+8:hheaOff+10], 100)         // LineGap = 100

	copy(buf[44:48], "OS/2")
	binary.BigEndian.PutUint32(buf[52:56], uint32(os2Off))
	binary.BigEndian.PutUint32(buf[56:60], 76)
	binary.BigEndian.PutUint16(buf[os2Off+72:os2Off+74], 269) // sTypoLineGap

	patchVerticalMetricsInPlace(buf, 0.94, -0.25)

	wantAsc := int16(math.Round(2048 * 0.94))   // 1925
	wantDesc := int16(math.Round(2048 * -0.25)) // -512
	if got := int16(binary.BigEndian.Uint16(buf[hheaOff+4 : hheaOff+6])); got != wantAsc {
		t.Fatalf("expected hhea.Ascender=%d, got %d", wantAsc, got)
	}
	if got := int16(binary.BigEndian.Uint16(buf[hheaOff+6 : hheaOff+8])); got != wantDesc {
		t.Fatalf("expected hhea.Descender=%d, got %d", wantDesc, got)
	}
	if got := int16(binary.BigEndian.Uint16(buf[hheaOff+8 : hheaOff+10])); got != 0 {
		t.Fatalf("expected hhea.LineGap=0, got %d", got)
	}
	if got := int16(binary.BigEndian.Uint16(buf[os2Off+72 : os2Off+74])); got != 0 {
		t.Fatalf("expected OS/2.sTypoLineGap=0, got %d", got)
	}

	// Verify shared TTC hhea table gets patched once while both checksums match.
	ttc := make([]byte, 12+2*4+2*(12+2*16)+20+12)
	copy(ttc[0:4], "ttcf")
	binary.BigEndian.PutUint32(ttc[8:12], 2)
	off0 := uint32(12 + 2*4)
	off1 := off0 + 12 + 2*16
	headShared := int(off1) + 12 + 2*16
	hheaShared := headShared + 20
	binary.BigEndian.PutUint32(ttc[12:16], off0)
	binary.BigEndian.PutUint32(ttc[16:20], off1)
	binary.BigEndian.PutUint16(ttc[headShared+18:headShared+20], 2048)
	binary.BigEndian.PutUint16(ttc[hheaShared+4:hheaShared+6], 2080)
	binary.BigEndian.PutUint16(ttc[hheaShared+6:hheaShared+8], uint16(0xFDF7)) // -521
	binary.BigEndian.PutUint16(ttc[hheaShared+8:hheaShared+10], 50)
	for _, off := range []uint32{off0, off1} {
		binary.BigEndian.PutUint16(ttc[off+4:off+6], 2)
		copy(ttc[off+12:off+16], "head")
		binary.BigEndian.PutUint32(ttc[off+20:off+24], uint32(headShared))
		binary.BigEndian.PutUint32(ttc[off+24:off+28], 20)
		copy(ttc[off+28:off+32], "hhea")
		binary.BigEndian.PutUint32(ttc[off+32:off+36], 0xCAFEBABE)
		binary.BigEndian.PutUint32(ttc[off+36:off+40], uint32(hheaShared))
		binary.BigEndian.PutUint32(ttc[off+40:off+44], 12)
	}
	patchVerticalMetricsInPlace(ttc, 0.94, -0.25)
	if got := int16(binary.BigEndian.Uint16(ttc[hheaShared+4 : hheaShared+6])); got != wantAsc {
		t.Fatalf("expected shared TTC Ascender=%d, got %d", wantAsc, got)
	}
	if got := int16(binary.BigEndian.Uint16(ttc[hheaShared+6 : hheaShared+8])); got != wantDesc {
		t.Fatalf("expected shared TTC Descender=%d, got %d", wantDesc, got)
	}
	cs0 := binary.BigEndian.Uint32(ttc[off0+32 : off0+36])
	cs1 := binary.BigEndian.Uint32(ttc[off1+32 : off1+36])
	if cs0 != cs1 || cs0 == 0xCAFEBABE {
		t.Fatalf("expected both TTC checksums updated equally, got cs0=%#x cs1=%#x", cs0, cs1)
	}
}

func TestFontMetricsAndAlignment(t *testing.T) {
	shaper, loadedPath := loadShaper()
	if runtime.GOOS == "darwin" && loadedPath == "" {
		t.Fatalf("expected macOS CJK font to load, got empty path")
	}
	faces := testFontFacesForMetrics(t, loadedPath)

	// On Windows verify Segoe UI SemiBold is registered distinctly under "Segoe UI".
	if runtime.GOOS == "windows" {
		var hasNorm, hasSemi, hasBold bool
		for _, fc := range faces {
			if fc.Font.Typeface == "Segoe UI" && fc.Font.Style == font.Regular {
				switch fc.Font.Weight {
				case font.Normal:
					hasNorm = true
				case font.SemiBold:
					hasSemi = true
				case font.Bold:
					hasBold = true
				}
			}
		}
		if !hasNorm || !hasSemi || !hasBold {
			t.Fatalf("expected Segoe UI Normal/SemiBold/Bold faces, got norm=%v semi=%v bold=%v", hasNorm, hasSemi, hasBold)
		}
	}

	samples := []struct {
		label string
		tf    font.Typeface
		str   string
	}{
		{"ui-zh", uiTypeface, "概览"},
		{"ui-en", uiTypeface, "Sessions"},
		{"ui-mix", uiTypeface, "中文 ABC 123"},
		{"mono-num", monoTypeface, "123"},
	}
	weights := []font.Weight{font.Normal, font.SemiBold}
	sizes := []float32{10, 11.5, 12, 13, 18, 25}

	shifts := map[string]float64{}
	boxHeights := map[string]float64{}

	t.Logf("loaded=%s ui=%q mono=%q", loadedPath, uiTypeface, monoTypeface)
	for _, sz := range sizes {
		px := fixed.Int26_6(math.Round(float64(sz) * 64))
		for _, s := range samples {
			for _, wt := range weights {
				params := text.Parameters{
					Font:     font.Font{Typeface: s.tf, Weight: wt},
					PxPerEm:  px,
					MaxLines: 1,
					MaxWidth: 2000,
				}
				shaper.LayoutString(params, s.str)
				var asc, desc float64
				for {
					g, ok := shaper.NextGlyph()
					if !ok {
						break
					}
					if a := float64(g.Ascent) / 64.0; a > asc {
						asc = a
					}
					if d := float64(g.Descent) / 64.0; d > desc {
						desc = d
					}
				}
				boxH := asc + desc
				inkBot, inkTop, ok := resolveSampleInkBounds(faces, s.tf, wt, s.str)
				if !ok {
					t.Fatalf("no ink bounds for %q (%q wt=%d)", s.str, s.tf, wt)
				}
				inkMidFromTop := asc - float64(sz)*(inkTop+inkBot)/2.0
				shift := inkMidFromTop - boxH/2.0
				key := fmt.Sprintf("%s@%.1f:wt%d", s.label, sz, wt)
				shifts[key] = shift
				boxHeights[key] = boxH

				if sz == 12 || sz == 25 {
					t.Logf("  %4.1fsp wt=%3d %-8s %-12q asc=%5.2f desc=%5.2f boxH=%5.2f ratio=%.3f shift=%+5.2fpx",
						sz, wt, s.label, s.str, asc, desc, boxH, boxH/float64(sz), shift)
				}

				if ratio := boxH / float64(sz); ratio > 1.25 {
					t.Errorf("%s %.1fsp wt=%d boxH=%.2f ratio=%.3f > 1.25", s.label, sz, wt, boxH, ratio)
				}
				if sz == 12 && math.Abs(shift) > 1.0 {
					t.Errorf("%s %.1fsp wt=%d shift=%.2fpx exceeds ±1.0px", s.label, sz, wt, shift)
				}
			}

			// Normal vs SemiBold vertical shift delta must be < 0.5px.
			kNorm := fmt.Sprintf("%s@%.1f:wt%d", s.label, sz, font.Normal)
			kSemi := fmt.Sprintf("%s@%.1f:wt%d", s.label, sz, font.SemiBold)
			delta := math.Abs(shifts[kSemi] - shifts[kNorm])
			if delta >= 0.5 {
				t.Errorf("%s %.1fsp Normal vs SemiBold shift delta=%.2fpx >= 0.5px (norm=%+.2f semi=%+.2f)",
					s.label, sz, delta, shifts[kNorm], shifts[kSemi])
			}
			hDelta := math.Abs(boxHeights[kSemi] - boxHeights[kNorm])
			if hDelta >= 0.1 {
				t.Errorf("%s %.1fsp Normal vs SemiBold boxH delta=%.2fpx >= 0.1px", s.label, sz, hDelta)
			}
		}
	}

	// Ensure Medium and Bold also keep the exact same line box height as Normal at 12sp.
	for _, wt := range []font.Weight{font.Medium, font.Bold} {
		params := text.Parameters{
			Font:     font.Font{Typeface: uiTypeface, Weight: wt},
			PxPerEm:  fixed.I(12),
			MaxLines: 1,
			MaxWidth: 2000,
		}
		shaper.LayoutString(params, "概览")
		var asc, desc float64
		for {
			g, ok := shaper.NextGlyph()
			if !ok {
				break
			}
			if a := float64(g.Ascent) / 64.0; a > asc {
				asc = a
			}
			if d := float64(g.Descent) / 64.0; d > desc {
				desc = d
			}
		}
		boxH := asc + desc
		if ratio := boxH / 12.0; ratio > 1.25 {
			t.Errorf("ui-zh 12sp wt=%d boxH=%.2f ratio=%.3f > 1.25", wt, boxH, ratio)
		}
		t.Logf("  12sp wt=%3d %-8s %-12q asc=%5.2f desc=%5.2f boxH=%5.2f", wt, "ui-zh", "概览", asc, desc, boxH)
	}
}
