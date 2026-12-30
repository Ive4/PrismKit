// SPDX-License-Identifier: MIT
package main

import (
	"encoding/binary"
	"math"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"

	"gioui.org/font"
	"gioui.org/font/gofont"
	"gioui.org/font/opentype"
	"gioui.org/text"
)

var (
	uiTypeface   font.Typeface
	monoTypeface font.Typeface
)

func init() {
	switch runtime.GOOS {
	case "windows":
		uiTypeface = "Segoe UI, Microsoft YaHei UI, Go"
		monoTypeface = "Cascadia Mono, Go Mono, Microsoft YaHei UI"
	case "darwin":
		uiTypeface = "Hiragino Sans GB, Go"
		monoTypeface = "Go Mono, Hiragino Sans GB"
	default:
		uiTypeface = "Go, Noto Sans CJK SC, WenQuanYi Micro Hei"
		monoTypeface = "Go Mono, Noto Sans CJK SC, WenQuanYi Micro Hei"
	}
}

// patchZeroLineGapInPlace zeroes hhea.LineGap and OS/2.sTypoLineGap in a TTF/OTF
// or TTC buffer so Gio (which places 100% of LineBounds.Gap below the baseline)
// keeps text vertically centered inside its line box.
func patchZeroLineGapInPlace(data []byte) {
	patchVerticalMetricsInPlace(data, 0, 0)
}

// patchVerticalMetricsInPlace zeroes hhea.LineGap and OS/2.sTypoLineGap, and when
// targetAscRatio > 0 or targetDescRatio < 0, clamps hhea.Ascender / hhea.Descender
// relative to head.unitsPerEm so Windows fonts with Win32-inflated hhea metrics
// match tight, vertically centered line boxes across scripts.
func patchVerticalMetricsInPlace(data []byte, targetAscRatio, targetDescRatio float64) {
	checksums := make(map[int]uint32, 4)
	tableChecksum := func(tOff, tLen int) uint32 {
		if sum, ok := checksums[tOff]; ok {
			return sum
		}
		var sum uint32
		end := tOff + tLen
		i := tOff
		for ; i+4 <= end; i += 4 {
			sum += binary.BigEndian.Uint32(data[i : i+4])
		}
		if i < end {
			var tail [4]byte
			copy(tail[:], data[i:end])
			sum += binary.BigEndian.Uint32(tail[:])
		}
		checksums[tOff] = sum
		return sum
	}
	patchOffsetTable := func(off uint32) {
		if int(off) < 0 || int(off)+12 > len(data) {
			return
		}
		numTables := int(binary.BigEndian.Uint16(data[off+4 : off+6]))
		var upem uint16
		for i := 0; i < numTables; i++ {
			rec := int(off) + 12 + i*16
			if rec+16 > len(data) {
				break
			}
			if string(data[rec:rec+4]) == "head" {
				tOff := int(binary.BigEndian.Uint32(data[rec+8 : rec+12]))
				tLen := int(binary.BigEndian.Uint32(data[rec+12 : rec+16]))
				if tOff >= 0 && tLen >= 20 && tOff+tLen <= len(data) {
					upem = binary.BigEndian.Uint16(data[tOff+18 : tOff+20])
				}
				break
			}
		}
		for i := 0; i < numTables; i++ {
			rec := int(off) + 12 + i*16
			if rec+16 > len(data) {
				break
			}
			tag := string(data[rec : rec+4])
			tOff := int(binary.BigEndian.Uint32(data[rec+8 : rec+12]))
			tLen := int(binary.BigEndian.Uint32(data[rec+12 : rec+16]))
			if tOff < 0 || tLen < 0 || tOff+tLen > len(data) {
				continue
			}
			switch tag {
			case "hhea":
				if tLen >= 10 {
					if _, done := checksums[tOff]; !done {
						if upem > 0 && targetAscRatio > 0 {
							targetAsc := int16(math.Round(float64(upem) * targetAscRatio))
							curAsc := int16(binary.BigEndian.Uint16(data[tOff+4 : tOff+6]))
							if curAsc > targetAsc {
								binary.BigEndian.PutUint16(data[tOff+4:tOff+6], uint16(targetAsc))
							}
						}
						if upem > 0 && targetDescRatio < 0 {
							targetDesc := int16(math.Round(float64(upem) * targetDescRatio))
							curDesc := int16(binary.BigEndian.Uint16(data[tOff+6 : tOff+8]))
							if curDesc < targetDesc {
								binary.BigEndian.PutUint16(data[tOff+6:tOff+8], uint16(targetDesc))
							}
						}
						data[tOff+8] = 0
						data[tOff+9] = 0
					}
					binary.BigEndian.PutUint32(data[rec+4:rec+8], tableChecksum(tOff, tLen))
				}
			case "OS/2":
				if tLen >= 74 {
					if _, done := checksums[tOff]; !done {
						data[tOff+72] = 0
						data[tOff+73] = 0
					}
					binary.BigEndian.PutUint32(data[rec+4:rec+8], tableChecksum(tOff, tLen))
				}
			}
		}
	}

	if len(data) >= 12 && string(data[:4]) == "ttcf" {
		numFonts := int(binary.BigEndian.Uint32(data[8:12]))
		for i := 0; i < numFonts; i++ {
			pos := 12 + i*4
			if pos+4 > len(data) {
				break
			}
			patchOffsetTable(binary.BigEndian.Uint32(data[pos : pos+4]))
		}
		return
	}
	patchOffsetTable(0)
}

func appendFaceFile(collection []font.FontFace, path string, weightOverride *font.Weight, filterTypeface string) ([]font.FontFace, bool) {
	return appendFaceFileOpt(collection, path, weightOverride, filterTypeface, false)
}

func appendFaceFileOpt(collection []font.FontFace, path string, weightOverride *font.Weight, filterTypeface string, zeroLineGap bool) ([]font.FontFace, bool) {
	return appendFaceFileFull(collection, path, "", weightOverride, filterTypeface, 0, 0, zeroLineGap)
}

func appendFaceFileFull(
	collection []font.FontFace,
	path string,
	typefaceOverride font.Typeface,
	weightOverride *font.Weight,
	filterTypeface string,
	targetAscRatio, targetDescRatio float64,
	zeroLineGap bool,
) ([]font.FontFace, bool) {
	data, err := os.ReadFile(path)
	if err != nil || len(data) == 0 {
		return collection, false
	}
	if zeroLineGap || targetAscRatio > 0 || targetDescRatio < 0 {
		patchVerticalMetricsInPlace(data, targetAscRatio, targetDescRatio)
	}
	faces, err := opentype.ParseCollection(data)
	if err != nil || len(faces) == 0 {
		return collection, false
	}
	var kept []font.FontFace
	for _, fc := range faces {
		if filterTypeface != "" && string(fc.Font.Typeface) != filterTypeface {
			continue
		}
		if typefaceOverride != "" {
			fc.Font.Typeface = typefaceOverride
		}
		if weightOverride != nil {
			fc.Font.Weight = *weightOverride
		}
		kept = append(kept, fc)
	}
	if len(kept) == 0 && filterTypeface != "" {
		// Fallback to all faces if expected UI face name was not present.
		for _, fc := range faces {
			if typefaceOverride != "" {
				fc.Font.Typeface = typefaceOverride
			}
			if weightOverride != nil {
				fc.Font.Weight = *weightOverride
			}
			kept = append(kept, fc)
		}
	}
	if len(kept) == 0 {
		return collection, false
	}
	return append(collection, kept...), true
}

func loadDarwinCJK(collection []font.FontFace) ([]font.FontFace, string) {
	// 1. Prefer Hiragino Sans GB (W3/W6) with LineGap zeroed in hhea & OS/2.
	// Original Hiragino Sans GB.ttc has LineGap = 0.50em (boxH = 1.50em), and
	// W3 is tagged Light (-100) while W6 is SemiBold (200), which caused Normal
	// text to fall back to Heiti SC and shift 3.09px vertically on weight change.
	// Remapping W3 -> Normal and zeroing LineGap gives boxH = 1.00em with ~0.0px
	// vertical centering shift across Normal/Medium/SemiBold/Bold.
	const hiraginoPath = "/System/Library/Fonts/Hiragino Sans GB.ttc"
	if data, err := os.ReadFile(hiraginoPath); err == nil && len(data) > 0 {
		patchZeroLineGapInPlace(data)
		if faces, err := opentype.ParseCollection(data); err == nil {
			var kept []font.FontFace
			for _, fc := range faces {
				if fc.Font.Typeface != "Hiragino Sans GB" {
					continue
				}
				if fc.Font.Weight == font.Light {
					fc.Font.Weight = font.Normal
				}
				kept = append(kept, fc)
			}
			if len(kept) > 0 {
				uiTypeface = "Hiragino Sans GB, Go"
				monoTypeface = "Go Mono, Hiragino Sans GB"
				return append(collection, kept...), hiraginoPath
			}
		}
	}

	// 2. Fallback to a single Heiti SC family (Light->Normal, Medium->SemiBold)
	// with LineGap zeroed (original 0.03em) so Normal and SemiBold stay locked
	// to the same family without cross-family metric jumps.
	wNorm := font.Normal
	wSemi := font.SemiBold
	var heitiPath string
	var okLight, okMed bool
	collection, okLight = appendFaceFileOpt(collection, "/System/Library/Fonts/STHeiti Light.ttc", &wNorm, "Heiti SC", true)
	if okLight {
		heitiPath = "/System/Library/Fonts/STHeiti Light.ttc"
		collection, okMed = appendFaceFileOpt(collection, "/System/Library/Fonts/STHeiti Medium.ttc", &wSemi, "Heiti SC", true)
		_ = okMed
	} else {
		collection, okMed = appendFaceFileOpt(collection, "/System/Library/Fonts/STHeiti Medium.ttc", &wNorm, "Heiti SC", true)
		if okMed {
			heitiPath = "/System/Library/Fonts/STHeiti Medium.ttc"
		}
	}
	if heitiPath != "" {
		uiTypeface = "Heiti SC, Go"
		monoTypeface = "Go Mono, Heiti SC"
		return collection, heitiPath
	}

	// 3. Last resort: Arial Unicode with LineGap zeroed.
	const arialUniPath = "/System/Library/Fonts/Supplemental/Arial Unicode.ttf"
	if data, err := os.ReadFile(arialUniPath); err == nil && len(data) > 0 {
		patchZeroLineGapInPlace(data)
		if faces, err := opentype.ParseCollection(data); err == nil && len(faces) > 0 {
			tf := string(faces[0].Font.Typeface)
			if tf != "" {
				uiTypeface = font.Typeface(tf + ", Go")
				monoTypeface = font.Typeface("Go Mono, " + tf)
			}
			return append(collection, faces...), arialUniPath
		}
	}
	return collection, ""
}

// loadFontCollection builds the exact normalized font collection used by loadShaper
// and font alignment tests so runtime and test metrics never diverge.
func loadFontCollection() ([]font.FontFace, string) {
	var collection []font.FontFace
	loadedPath := ""

	switch runtime.GOOS {
	case "windows":
		winDir := os.Getenv("WINDIR")
		if winDir == "" {
			winDir = `C:\Windows`
		}
		fontsDir := filepath.Join(winDir, "Fonts")

		wNorm := font.Normal
		wSemi := font.SemiBold
		wBold := font.Bold

		// Normalize Windows Win32-inflated hhea metrics (Segoe UI 1.079/-0.251,
		// Microsoft YaHei UI 1.016/-0.254) down to 0.94/-0.25 (boxH = 1.19em),
		// matching Cascadia Mono (1.162em) and Go Regular (1.156em) with centered ink.
		const (
			winTargetAsc  = 0.94
			winTargetDesc = -0.25
		)

		// 1. Segoe UI with native Regular / SemiBold / Bold weights unified under "Segoe UI".
		// seguisb.ttf reports family name "Segoe UI Semibold", so override it explicitly.
		collection, _ = appendFaceFileFull(collection, filepath.Join(fontsDir, "segoeui.ttf"), "Segoe UI", &wNorm, "", winTargetAsc, winTargetDesc, true)
		collection, _ = appendFaceFileFull(collection, filepath.Join(fontsDir, "seguisb.ttf"), "Segoe UI", &wSemi, "", winTargetAsc, winTargetDesc, true)
		collection, _ = appendFaceFileFull(collection, filepath.Join(fontsDir, "segoeuib.ttf"), "Segoe UI", &wBold, "", winTargetAsc, winTargetDesc, true)

		// 2. Microsoft YaHei UI only (baseline matches Segoe UI & Cascadia Mono cleanly).
		loadedCJK := 0
		for _, cjk := range []struct {
			name   string
			filter string
			weight *font.Weight
		}{
			{"msyh.ttc", "Microsoft YaHei UI", &wNorm},
			{"msyhbd.ttc", "Microsoft YaHei UI", &wBold},
			{"simhei.ttf", "", &wNorm},
		} {
			p := filepath.Join(fontsDir, cjk.name)
			var ok bool
			collection, ok = appendFaceFileFull(collection, p, "", cjk.weight, cjk.filter, winTargetAsc, winTargetDesc, true)
			if ok {
				if loadedPath == "" {
					loadedPath = p
				}
				loadedCJK++
				if loadedCJK >= 2 {
					break
				}
			}
		}

		// 3. Cascadia Mono (native 0.928/-0.234 with zero LineGap, matches normalized UI fonts cleanly).
		collection, _ = appendFaceFile(collection, filepath.Join(fontsDir, "CascadiaMono.ttf"), &wNorm, "")
	case "darwin":
		collection, loadedPath = loadDarwinCJK(collection)
	default:
		loadedCount := 0
		for _, candidate := range candidateCJKFontPaths() {
			if candidate == "" {
				continue
			}
			var ok bool
			collection, ok = appendFaceFile(collection, candidate, nil, "")
			if ok {
				if loadedPath == "" {
					loadedPath = candidate
				}
				loadedCount++
				if loadedCount >= 2 {
					break
				}
			}
		}
	}

	// Always include bundled Go fonts as guaranteed Latin/digit/mono fallback.
	collection = append(collection, gofont.Collection()...)
	return collection, loadedPath
}

// loadShaper builds a text shaper tuned for crisp mixed Latin + CJK rendering
// without scanning all system fonts (via text.NoSystemFonts()).
func loadShaper() (*text.Shaper, string) {
	collection, loadedPath := loadFontCollection()
	return text.NewShaper(text.NoSystemFonts(), text.WithCollection(collection)), loadedPath
}

func candidateCJKFontPaths() []string {
	switch runtime.GOOS {
	case "darwin":
		return []string{
			"/System/Library/Fonts/Hiragino Sans GB.ttc",
			"/System/Library/Fonts/STHeiti Medium.ttc",
			"/System/Library/Fonts/STHeiti Light.ttc",
			"/System/Library/Fonts/Supplemental/Arial Unicode.ttf",
		}
	default:
		list := []string{
			"/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc",
			"/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc",
			"/usr/share/fonts/noto-cjk/NotoSansCJK-Regular.ttc",
			"/usr/share/fonts/noto-cjk/NotoSansCJK-Bold.ttc",
			"/usr/share/fonts/truetype/noto/NotoSansSC-Regular.ttf",
			"/usr/share/fonts/truetype/noto/NotoSansSC-Bold.ttf",
			"/usr/share/fonts/opentype/noto/NotoSansSC-Regular.otf",
			"/usr/share/fonts/opentype/noto/NotoSansSC-Bold.otf",
			"/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc",
			"/usr/share/fonts/truetype/wqy/wqy-microhei.ttc",
			"/usr/share/fonts/truetype/arphic/uming.ttc",
		}
		if fc, err := exec.LookPath("fc-match"); err == nil {
			if out, err := exec.Command(fc, "-f", "%{file}", ":lang=zh").Output(); err == nil {
				p := strings.TrimSpace(string(out))
				if p != "" {
					list = append([]string{p}, list...)
				}
			}
		}
		return list
	}
}
