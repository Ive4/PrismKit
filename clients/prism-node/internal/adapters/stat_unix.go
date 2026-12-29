// SPDX-License-Identifier: MIT
//go:build darwin || linux || freebsd || openbsd || netbsd || dragonfly

package adapters

import (
	"os"
	"syscall"
)

func fileInode(info os.FileInfo) uint64 {
	if info == nil {
		return 0
	}
	if st, ok := info.Sys().(*syscall.Stat_t); ok && st != nil {
		return st.Ino
	}
	return 0
}
