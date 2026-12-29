// SPDX-License-Identifier: MIT
//go:build windows

package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
)

var (
	modKernel32 = windows.NewLazySystemDLL("kernel32.dll")

	procOpenClipboard    = modUser32.NewProc("OpenClipboard")
	procCloseClipboard   = modUser32.NewProc("CloseClipboard")
	procEmptyClipboard   = modUser32.NewProc("EmptyClipboard")
	procGetClipboardData = modUser32.NewProc("GetClipboardData")
	procSetClipboardData = modUser32.NewProc("SetClipboardData")

	procGlobalAlloc   = modKernel32.NewProc("GlobalAlloc")
	procGlobalFree    = modKernel32.NewProc("GlobalFree")
	procGlobalLock    = modKernel32.NewProc("GlobalLock")
	procGlobalSize    = modKernel32.NewProc("GlobalSize")
	procGlobalUnlock  = modKernel32.NewProc("GlobalUnlock")
	procRtlMoveMemory = modKernel32.NewProc("RtlMoveMemory")
)

const (
	cfUnicodeText = 13
	gmemMoveable  = 0x0002
)

// copyToOSClipboard writes UTF-16 text directly to the Win32 clipboard with no subprocess or console flash.
func copyToOSClipboard(text string) {
	if text == "" {
		return
	}
	sanitized := strings.ReplaceAll(text, "\x00", "")
	utf16, err := syscall.UTF16FromString(sanitized)
	if err != nil || len(utf16) == 0 {
		return
	}

	runtime.LockOSThread()
	defer runtime.UnlockOSThread()

	var opened bool
	for i := 0; i < 6; i++ {
		r, _, _ := procOpenClipboard.Call(0)
		if r != 0 {
			opened = true
			break
		}
		time.Sleep(10 * time.Millisecond)
	}
	if !opened {
		return
	}
	defer procCloseClipboard.Call()

	r, _, _ := procEmptyClipboard.Call()
	if r == 0 {
		return
	}

	byteLen := uintptr(len(utf16) * 2)
	hMem, _, _ := procGlobalAlloc.Call(gmemMoveable, byteLen)
	if hMem == 0 {
		return
	}
	ptr, _, _ := procGlobalLock.Call(hMem)
	if ptr == 0 {
		_, _, _ = procGlobalFree.Call(hMem)
		return
	}
	_, _, _ = procRtlMoveMemory.Call(ptr, uintptr(unsafe.Pointer(&utf16[0])), byteLen)
	_, _, _ = procGlobalUnlock.Call(hMem)

	res, _, _ := procSetClipboardData.Call(cfUnicodeText, hMem)
	if res == 0 {
		// Ownership stays with caller only if SetClipboardData failed.
		_, _, _ = procGlobalFree.Call(hMem)
	}
}

// readFromOSClipboard reads UTF-16 text directly from the Win32 clipboard with no subprocess or console flash.
func readFromOSClipboard() string {
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()

	var opened bool
	for i := 0; i < 6; i++ {
		r, _, _ := procOpenClipboard.Call(0)
		if r != 0 {
			opened = true
			break
		}
		time.Sleep(10 * time.Millisecond)
	}
	if !opened {
		return ""
	}
	defer procCloseClipboard.Call()

	hMem, _, _ := procGetClipboardData.Call(cfUnicodeText)
	if hMem == 0 {
		return ""
	}
	ptr, _, _ := procGlobalLock.Call(hMem)
	if ptr == 0 {
		return ""
	}
	defer procGlobalUnlock.Call(hMem)

	byteLen, _, _ := procGlobalSize.Call(hMem)
	if byteLen < 2 {
		return ""
	}
	const maxBytes = 8 * 1024 * 1024
	if byteLen > maxBytes {
		byteLen = maxBytes
	}
	u16Len := int(byteLen / 2)
	buf := make([]uint16, u16Len)
	_, _, _ = procRtlMoveMemory.Call(uintptr(unsafe.Pointer(&buf[0])), ptr, uintptr(u16Len*2))
	return windows.UTF16ToString(buf)
}

// revealOSPath reveals a file in Explorer or opens a directory directly.
func revealOSPath(target string) error {
	trimmed := strings.TrimSpace(target)
	if trimmed == "" {
		return os.ErrNotExist
	}
	cleaned := filepath.Clean(trimmed)
	info, err := os.Stat(cleaned)
	if err != nil {
		if os.IsNotExist(err) {
			return os.ErrNotExist
		}
		return err
	}
	if info.IsDir() {
		return exec.Command("explorer", cleaned).Start()
	}
	return exec.Command("explorer", "/select,"+cleaned).Start()
}
