// SPDX-License-Identifier: MIT
//go:build windows

package main

import (
	"sync"
	"syscall"
	"unsafe"

	"gioui.org/app"
	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

var (
	modDwmapi = windows.NewLazySystemDLL("dwmapi.dll")
	modUser32 = windows.NewLazySystemDLL("user32.dll")

	procDwmSetWindowAttribute    = modDwmapi.NewProc("DwmSetWindowAttribute")
	procCreateIconFromResourceEx = modUser32.NewProc("CreateIconFromResourceEx")
	procPostMessageW             = modUser32.NewProc("PostMessageW")
	procDestroyIcon              = modUser32.NewProc("DestroyIcon")
	procEnumWindows              = modUser32.NewProc("EnumWindows")
	procGetWindowThreadProcessId = modUser32.NewProc("GetWindowThreadProcessId")
	procIsWindowVisible          = modUser32.NewProc("IsWindowVisible")
	procIsIconic                 = modUser32.NewProc("IsIconic")
	procShowWindow               = modUser32.NewProc("ShowWindow")
	procSetForegroundWindow      = modUser32.NewProc("SetForegroundWindow")
	procAllowSetForegroundWindow = modUser32.NewProc("AllowSetForegroundWindow")
)

const (
	dwmwaUseImmersiveDarkMode       = 20
	dwmwaUseImmersiveDarkModeLegacy = 19
	dwmwaBorderColor                = 34
	dwmwaCaptionColor               = 35
	dwmwaTextColor                  = 36

	wmSetIcon = 0x0080
	iconSmall = 0
	iconBig   = 1
	swRestore = 9
)

func detectSystemDarkModeUncached() bool {
	k, err := registry.OpenKey(
		registry.CURRENT_USER,
		`Software\Microsoft\Windows\CurrentVersion\Themes\Personalize`,
		registry.QUERY_VALUE,
	)
	if err != nil {
		return false
	}
	defer k.Close()

	val, _, err := k.GetIntegerValue("AppsUseLightTheme")
	if err != nil {
		return false
	}
	return val == 0
}

func isFastSystemDarkMode() bool {
	return true
}

func extractWin32HWND(ev any) (uintptr, bool) {
	e, ok := ev.(app.Win32ViewEvent)
	if !ok || !e.Valid() {
		return 0, false
	}
	return e.HWND, true
}

func applyWin32WindowChrome(hwnd uintptr, dark bool) {
	if hwnd == 0 {
		return
	}
	var darkVal uint32
	if dark {
		darkVal = 1
	}
	r, _, _ := procDwmSetWindowAttribute.Call(
		hwnd,
		dwmwaUseImmersiveDarkMode,
		uintptr(unsafe.Pointer(&darkVal)),
		unsafe.Sizeof(darkVal),
	)
	if r != 0 {
		_, _, _ = procDwmSetWindowAttribute.Call(
			hwnd,
			dwmwaUseImmersiveDarkModeLegacy,
			uintptr(unsafe.Pointer(&darkVal)),
			unsafe.Sizeof(darkVal),
		)
	}

	// Win11 seamless Warm Graphite caption/text/border colors (BGR COLORREF); ignored on Win10.
	captionCol := uint32(0x00FFFFFF) // SurfaceCard Light (#FFFFFF)
	textCol := uint32(0x002B2D2E)    // TextPrimary Light (#2E2D2B)
	borderCol := uint32(0x00DFE3E6)  // BorderSubtle Light (#E6E3DF)
	if dark {
		captionCol = 0x001C1D1E // SurfaceCard Dark (#1E1D1C)
		textCol = 0x00E6EAEC    // TextPrimary Dark (#ECEAE6)
		borderCol = 0x002D2F30  // BorderSubtle Dark (#302F2D)
	}
	_, _, _ = procDwmSetWindowAttribute.Call(hwnd, dwmwaCaptionColor, uintptr(unsafe.Pointer(&captionCol)), unsafe.Sizeof(captionCol))
	_, _, _ = procDwmSetWindowAttribute.Call(hwnd, dwmwaTextColor, uintptr(unsafe.Pointer(&textCol)), unsafe.Sizeof(textCol))
	_, _, _ = procDwmSetWindowAttribute.Call(hwnd, dwmwaBorderColor, uintptr(unsafe.Pointer(&borderCol)), unsafe.Sizeof(borderCol))
}

func destroyWin32WindowIcons() {
	winIconMu.Lock()
	bigH, smallH := winIconBigH, winIconSmallH
	winIconBigH, winIconSmallH = 0, 0
	winIconMu.Unlock()
	if bigH != 0 {
		_, _, _ = procDestroyIcon.Call(bigH)
	}
	if smallH != 0 {
		_, _, _ = procDestroyIcon.Call(smallH)
	}
}

var (
	winIconMu     sync.Mutex
	winIconBigH   uintptr
	winIconSmallH uintptr
)

func createHICONFromPNG(size int) uintptr {
	pngBytes := buildIconPNG(size)
	if len(pngBytes) == 0 {
		return 0
	}
	h, _, _ := procCreateIconFromResourceEx.Call(
		uintptr(unsafe.Pointer(&pngBytes[0])),
		uintptr(len(pngBytes)),
		1,
		0x00030000,
		uintptr(size),
		uintptr(size),
		0,
	)
	return h
}

func applyWin32WindowIcon(hwnd uintptr) {
	if hwnd == 0 {
		return
	}
	winIconMu.Lock()
	if winIconBigH == 0 {
		winIconBigH = createHICONFromPNG(64)
	}
	if winIconSmallH == 0 {
		winIconSmallH = createHICONFromPNG(32)
	}
	bigH, smallH := winIconBigH, winIconSmallH
	winIconMu.Unlock()

	if bigH != 0 {
		_, _, _ = procPostMessageW.Call(hwnd, wmSetIcon, iconBig, bigH)
	}
	if smallH != 0 {
		_, _, _ = procPostMessageW.Call(hwnd, wmSetIcon, iconSmall, smallH)
	}
}

var (
	focusSearchMu      sync.Mutex
	focusTargetPID     uint32
	focusFoundHWND     uintptr
	enumWindowsOnce    sync.Once
	enumWindowsFocusCB uintptr
)

func initEnumWindowsFocusCB() {
	enumWindowsOnce.Do(func() {
		enumWindowsFocusCB = syscall.NewCallback(func(hwnd uintptr, _ uintptr) uintptr {
			var wpid uint32
			_, _, _ = procGetWindowThreadProcessId.Call(hwnd, uintptr(unsafe.Pointer(&wpid)))
			if wpid != focusTargetPID {
				return 1
			}
			vis, _, _ := procIsWindowVisible.Call(hwnd)
			if vis == 0 {
				return 1
			}
			focusFoundHWND = hwnd
			return 0
		})
	})
}

func focusProcessWindow(pid int) bool {
	if pid <= 0 {
		return false
	}
	initEnumWindowsFocusCB()

	focusSearchMu.Lock()
	focusTargetPID = uint32(pid)
	focusFoundHWND = 0
	_, _, _ = procEnumWindows.Call(enumWindowsFocusCB, 0)
	found := focusFoundHWND
	focusSearchMu.Unlock()

	if found == 0 {
		return false
	}
	iconic, _, _ := procIsIconic.Call(found)
	if iconic != 0 {
		_, _, _ = procShowWindow.Call(found, swRestore)
	}
	_, _, _ = procSetForegroundWindow.Call(found)
	return true
}

// allowSetForegroundAny lets the already-running instance (and its window
// child process) steal focus when a second launch hands activation over to it.
func allowSetForegroundAny() {
	const asfwAny = ^uint32(0)
	_, _, _ = procAllowSetForegroundWindow.Call(uintptr(asfwAny))
}
