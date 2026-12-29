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

// loadShaper builds a text shaper prioritizing local CJK sans-serif fonts (up to
// two weight files for regular + semibold/bold) so headings and body copy render
// crisply without bloating the binary.
func loadShaper() (*text.Shaper, string) {
	var collection []font.FontFace
	loadedPath := ""
	loadedCount := 0

	for _, candidate := range candidateCJKFontPaths() {
		if candidate == "" {
			continue
		}
		data, err := os.ReadFile(candidate)
		if err != nil || len(data) == 0 {
			continue
		}
		faces, err := opentype.ParseCollection(data)
		if err != nil || len(faces) == 0 {
			continue
		}
		collection = append(collection, faces...)
		if loadedPath == "" {
			loadedPath = candidate
		}
		loadedCount++
		if loadedCount >= 2 {
			break
		}
	}

	// Always include bundled Go fonts as clean Latin/digit/mono ("Go Mono") fallback.
	collection = append(collection, gofont.Collection()...)
	return text.NewShaper(text.WithCollection(collection)), loadedPath
}

func candidateCJKFontPaths() []string {
	switch runtime.GOOS {
	case "windows":
		winDir := os.Getenv("WINDIR")
		if winDir == "" {
			winDir = `C:\Windows`
		}
		fonts := filepath.Join(winDir, "Fonts")
		return []string{
			filepath.Join(fonts, "msyh.ttc"),
			filepath.Join(fonts, "msyhbd.ttc"),
			filepath.Join(fonts, "simhei.ttf"),
			filepath.Join(fonts, "simsun.ttc"),
		}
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
