// SPDX-License-Identifier: MIT
//go:build windows

package protocol

import (
	"os"
	"path/filepath"
	"syscall"
	"unsafe"
)

func platformTailscaleCLICandidates() []string {
	var out []string
	addJoin := func(base string, elems ...string) {
		if base == "" {
			return
		}
		parts := append([]string{base}, elems...)
		out = append(out, filepath.Join(parts...))
	}

	if pf := os.Getenv("ProgramFiles"); pf != "" {
		addJoin(pf, "Tailscale", "tailscale.exe")
		addJoin(pf, "Tailscale IPN", "tailscale.exe")
	}
	if pf86 := os.Getenv("ProgramFiles(x86)"); pf86 != "" {
		addJoin(pf86, "Tailscale", "tailscale.exe")
		addJoin(pf86, "Tailscale IPN", "tailscale.exe")
	}
	if localAppData := os.Getenv("LOCALAPPDATA"); localAppData != "" {
		addJoin(localAppData, "Programs", "Tailscale", "tailscale.exe")
		addJoin(localAppData, "Tailscale", "tailscale.exe")
	}

	out = append(out,
		`C:\Program Files\Tailscale\tailscale.exe`,
		`C:\Program Files (x86)\Tailscale\tailscale.exe`,
	)

	if imgPath := readTailscaleServiceImagePath(); imgPath != "" {
		if cliPath := extractTailscaleCLIPathFromServiceImagePath(imgPath); cliPath != "" {
			out = append(out, cliPath)
		}
	}

	if appData := os.Getenv("APPDATA"); appData != "" {
		addJoin(appData, "com.follow", "clash", "bin", "tailscale.cmd")
	}

	return out
}

func readTailscaleServiceImagePath() string {
	keyPtr, err := syscall.UTF16PtrFromString(`SYSTEM\CurrentControlSet\Services\Tailscale`)
	if err != nil {
		return ""
	}
	var hKey syscall.Handle
	if err := syscall.RegOpenKeyEx(syscall.HKEY_LOCAL_MACHINE, keyPtr, 0, syscall.KEY_READ, &hKey); err != nil {
		return ""
	}
	defer syscall.RegCloseKey(hKey)

	valPtr, err := syscall.UTF16PtrFromString("ImagePath")
	if err != nil {
		return ""
	}
	var valType uint32
	var size uint32
	if err := syscall.RegQueryValueEx(hKey, valPtr, nil, &valType, nil, &size); err != nil || size == 0 {
		return ""
	}
	if valType != syscall.REG_SZ && valType != syscall.REG_EXPAND_SZ {
		return ""
	}
	buf := make([]uint16, size/2+1)
	if err := syscall.RegQueryValueEx(hKey, valPtr, nil, &valType, (*byte)(unsafe.Pointer(&buf[0])), &size); err != nil {
		return ""
	}
	return syscall.UTF16ToString(buf)
}
