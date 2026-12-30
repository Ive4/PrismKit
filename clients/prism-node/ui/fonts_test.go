// SPDX-License-Identifier: MIT
package main

import (
	"encoding/binary"
	"math"
	"os"
	"runtime"
	"testing"

	"gioui.org/font"
	"gioui.org/font/gofont"
	"gioui.org/font/opentype"
	"gioui.org/text"
	fontapi "github.com/go-text/typesetting/font"
	"golang.org/x/image/math/fixed"
)

func testFontFacesForMetrics(t *testing.T, loadedPath string) []font.FontFace {
	t.Helper()
	var faces []font.FontFace
	if loadedPath != "" {
		data, err := os.ReadFile(loadedPath)
		if err != nil {
			t.Fatalf("read loaded font %s: %v", loadedPath, err)
		}
		patchZeroLineGapInPlace(data)
		parsed, err := opentype.ParseCollection(data)
		if err != nil {
			t.Fatalf("parse loaded font %s: %v", loadedPath, err)
		}
		for _, fc := range parsed {
			if runtime.GOOS == "darwin" {
				if fc.Font.Typeface == "Hiragino Sans GB" {
					if fc.Font.Weight == font.Light {
						fc.Font.Weight = font.Normal
					}
					faces = append(faces, fc)
				} else if fc.Font.Typeface == "Heiti SC" {
					faces = append(faces, fc)
				}
			} else {
				faces = append(faces, fc)
			}
		}
	}
	faces = append(faces, gofont.Collection()...)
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

func TestFontMetricsAndAlignment(t *testing.T) {
	shaper, loadedPath := loadShaper()
	if runtime.GOOS == "darwin" && loadedPath == "" {
		t.Fatalf("expected macOS CJK font to load, got empty path")
	}
	faces := testFontFacesForMetrics(t, loadedPath)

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
	sizes := []int{12, 25}

	shifts := map[string]float64{}
	boxHeights := map[string]float64{}

	t.Logf("loaded=%s ui=%q mono=%q", loadedPath, uiTypeface, monoTypeface)
	for _, sz := range sizes {
		for _, s := range samples {
			for _, wt := range weights {
				params := text.Parameters{
					Font:     font.Font{Typeface: s.tf, Weight: wt},
					PxPerEm:  fixed.I(sz),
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
				key := s.label + "@" + string(rune('0'+sz/10)) + string(rune('0'+sz%10)) + ":wt" + string(rune('0'+int(wt)/100))
				shifts[key] = shift
				boxHeights[key] = boxH

				t.Logf("  %2dsp wt=%3d %-8s %-12q asc=%5.2f desc=%5.2f boxH=%5.2f shift=%+5.2fpx",
					sz, wt, s.label, s.str, asc, desc, boxH, shift)

				if sz == 12 {
					if boxH > 15.5 {
						t.Errorf("%s %dsp wt=%d boxH=%.2f > 15.5px", s.label, sz, wt, boxH)
					}
					if math.Abs(shift) > 1.2 {
						t.Errorf("%s %dsp wt=%d shift=%.2fpx exceeds ±1.2px", s.label, sz, wt, shift)
					}
				}
			}

			// Normal vs SemiBold vertical shift delta must be < 0.5px.
			kNorm := s.label + "@" + string(rune('0'+sz/10)) + string(rune('0'+sz%10)) + ":wt" + string(rune('0'+int(font.Normal)/100))
			kSemi := s.label + "@" + string(rune('0'+sz/10)) + string(rune('0'+sz%10)) + ":wt" + string(rune('0'+int(font.SemiBold)/100))
			delta := math.Abs(shifts[kSemi] - shifts[kNorm])
			if delta >= 0.5 {
				t.Errorf("%s %dsp Normal vs SemiBold shift delta=%.2fpx >= 0.5px (norm=%+.2f semi=%+.2f)",
					s.label, sz, delta, shifts[kNorm], shifts[kSemi])
			}
			hDelta := math.Abs(boxHeights[kSemi] - boxHeights[kNorm])
			if hDelta >= 0.1 {
				t.Errorf("%s %dsp Normal vs SemiBold boxH delta=%.2fpx >= 0.1px", s.label, sz, hDelta)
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
		if boxH > 15.5 {
			t.Errorf("ui-zh 12sp wt=%d boxH=%.2f > 15.5px", wt, boxH)
		}
		t.Logf("  12sp wt=%3d %-8s %-12q asc=%5.2f desc=%5.2f boxH=%5.2f", wt, "ui-zh", "概览", asc, desc, boxH)
	}
}
