// SPDX-License-Identifier: MIT
package main

import (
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

func appendFaceFile(collection []font.FontFace, path string, weightOverride *font.Weight, filterTypeface string) ([]font.FontFace, bool) {
	data, err := os.ReadFile(path)
	if err != nil || len(data) == 0 {
		return collection, false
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
		if weightOverride != nil {
			fc.Font.Weight = *weightOverride
		}
		kept = append(kept, fc)
	}
	if len(kept) == 0 && filterTypeface != "" {
		// Fallback to all faces if expected UI face name was not present.
		for _, fc := range faces {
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

// loadShaper builds a text shaper tuned for crisp mixed Latin + CJK rendering
// without scanning all system fonts (via text.NoSystemFonts()).
func loadShaper() (*text.Shaper, string) {
	var collection []font.FontFace
	loadedPath := ""

	if runtime.GOOS == "windows" {
		winDir := os.Getenv("WINDIR")
		if winDir == "" {
			winDir = `C:\Windows`
		}
		fontsDir := filepath.Join(winDir, "Fonts")

		wNorm := font.Normal
		wSemi := font.SemiBold
		wBold := font.Bold

		// 1. Segoe UI with native Regular / SemiBold / Bold weights for crisp Latin & tabular numerals.
		collection, _ = appendFaceFile(collection, filepath.Join(fontsDir, "segoeui.ttf"), &wNorm, "")
		collection, _ = appendFaceFile(collection, filepath.Join(fontsDir, "seguisb.ttf"), &wSemi, "")
		collection, _ = appendFaceFile(collection, filepath.Join(fontsDir, "segoeuib.ttf"), &wBold, "")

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
			collection, ok = appendFaceFile(collection, p, cjk.weight, cjk.filter)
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

		// 3. Cascadia Mono (baseline ratio 0.80, matches Segoe UI & YaHei UI cleanly).
		collection, _ = appendFaceFile(collection, filepath.Join(fontsDir, "CascadiaMono.ttf"), &wNorm, "")
	} else {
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
